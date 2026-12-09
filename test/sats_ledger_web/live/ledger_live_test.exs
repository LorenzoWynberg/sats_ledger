defmodule SatsLedgerWeb.LedgerLiveTest do
  # Not async: the LiveView runs in its own process, which shares this
  # test's sandboxed database connection only in shared mode.
  use SatsLedgerWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import SatsLedger.LedgerFixtures

  alias SatsLedger.Lightning

  defp token(account), do: Phoenix.Token.sign(SatsLedgerWeb.Endpoint, "session", account.id)

  defp open(conn, token), do: conn |> put_connect_params(%{"token" => token}) |> live(~p"/ledger")

  test "shows nothing before the websocket connects", %{conn: conn} do
    assert conn |> get(~p"/ledger") |> html_response(200) =~ "Connecting"
  end

  test "is for admins only", %{conn: conn} do
    {:ok, _view, html} = live(conn, ~p"/ledger")
    assert html =~ "Sign in to your wallet"

    {:ok, _view, html} = open(conn, token(account_fixture()))
    assert html =~ "your account isn&#39;t one"
  end

  test "a transfer shows up at once, and the ledger still sums to zero", %{conn: conn} do
    external = external_account_fixture()
    admin = account_fixture() |> Ecto.Changeset.change(admin: true) |> SatsLedger.Repo.update!()
    ana = account_fixture(%{name: "Ana"})

    {:ok, view, html} = open(conn, token(admin))
    assert html =~ "No transfers yet."

    fund(external, ana, 21_000)

    # The broadcast is sent before `fund` returns, so it is already in the
    # LiveView's mailbox; `render/1` is a call it answers after handling it.
    html = render(view)
    assert html =~ "21,000"
    assert html =~ "adds up to 0. The ledger balances."
    assert has_element?(view, "#account-#{ana.id}.flash")
  end

  describe "Lightning" do
    setup %{conn: conn} do
      external = external_account_fixture()
      lightning_account_fixture()
      admin = account_fixture() |> Ecto.Changeset.change(admin: true) |> SatsLedger.Repo.update!()
      ana = account_fixture(%{name: "Ana"})
      fund(external, ana, 10_000)
      key = lightning_key_fixture(ana)

      %{conn: conn, admin: admin, ana: ana, key: key}
    end

    defp pay(key, url, amount) do
      {:ok, payment} =
        Lightning.reserve(key, %{
          idempotency_key: unique_key(),
          url: url,
          macaroon: "AgEEbHNhdAJCAAA",
          payment_request: "lnbcrt#{System.unique_integer([:positive])}",
          payment_hash: Base.encode16(:crypto.strong_rand_bytes(32), case: :lower),
          amount_sat: amount,
          fee_budget_sat: 10
        })

      payment
    end

    test "the panel lists recent payments and the lightning account's balance", %{
      conn: conn,
      admin: admin,
      key: key
    } do
      paid = pay(key, "http://seller.test:8081/btc", 1_000)
      {:ok, _} = Lightning.settle(paid, {:succeeded, %{preimage: "00", fee_msat: 1_500}})
      failed = pay(key, "http://other.test/quote", 500)
      {:ok, _} = Lightning.settle(failed, {:failed, "FAILURE_REASON_NO_ROUTE"})

      {:ok, view, html} = open(conn, token(admin))

      assert has_element?(view, "#payment-#{paid.id}", "seller.test")
      assert has_element?(view, "#payment-#{paid.id}", "test agent")
      assert has_element?(view, "#payment-#{paid.id}", "1,000")
      assert has_element?(view, "#payment-#{paid.id}", "fee 2")
      assert has_element?(view, "#payment-#{paid.id} .badge.succeeded")
      assert has_element?(view, "#payment-#{failed.id} .badge.failed")
      # 1,000 paid + 2 fee left through Lightning; the failed one was refunded.
      assert has_element?(view, "#lightning .card-head", "1,002")
      assert html =~ "Lightning network"
      assert html =~ "adds up to 0. The ledger balances."
    end

    test "a payment goes from pending to succeeded without a reload", %{
      conn: conn,
      admin: admin,
      key: key
    } do
      {:ok, view, html} = open(conn, token(admin))
      assert html =~ "No Lightning payments yet."

      # Each broadcast is sent before the call returns, so it is already in
      # the LiveView's mailbox when `has_element?/2` asks it to render.
      payment = pay(key, "http://seller.test/btc", 1_000)
      assert has_element?(view, "#payment-#{payment.id} .badge.pending")
      assert has_element?(view, "#payment-#{payment.id}", "fee ≤ 10")

      {:ok, _} = Lightning.settle(payment, {:succeeded, %{preimage: "00", fee_msat: 1_000}})
      assert has_element?(view, "#payment-#{payment.id}.flash .badge.succeeded")
      refute has_element?(view, "#payment-#{payment.id} .badge.pending")
      assert render(view) =~ "adds up to 0. The ledger balances."
    end

    test "Lightning transfers have their own kind, and are not payments", %{
      conn: conn,
      admin: admin,
      key: key
    } do
      pay(key, "http://seller.test/btc", 4_321)
      {:ok, view, _html} = open(conn, token(admin))

      view |> form("#transfer-filters", %{type: "payment"}) |> render_change()
      refute has_element?(view, "#transfers li", "4,331")

      view |> form("#transfer-filters", %{type: "lightning"}) |> render_change()
      assert_patch(view, ~p"/ledger?type=lightning")
      assert has_element?(view, "#transfers li", "Ana → Lightning network")
      assert has_element?(view, "#transfers li", "4,331")
      refute has_element?(view, "#transfers li", "10,000")
    end
  end

  describe "filters" do
    setup %{conn: conn} do
      external = external_account_fixture()
      admin = account_fixture() |> Ecto.Changeset.change(admin: true) |> SatsLedger.Repo.update!()
      ana = account_fixture(%{name: "Ana"})
      bob = account_fixture(%{name: "Bob"})
      make_friends([ana, bob])
      fund(external, ana, 1_000)
      {:ok, _} = transfer(%{from_id: ana.id, to_id: bob.id, amount: 300}, unique_key())

      {:ok, view, _html} = open(conn, token(admin))
      %{view: view, ana: ana, bob: bob}
    end

    test "by kind, and the choice goes in the URL", %{view: view} do
      view |> form("#transfer-filters", %{type: "payment"}) |> render_change()
      assert_patch(view, ~p"/ledger?type=payment")
      assert has_element?(view, "#transfers li", "300")
      refute has_element?(view, "#transfers li", "1,000")

      view |> form("#transfer-filters", %{type: "deposit"}) |> render_change()
      assert has_element?(view, "#transfers li", "1,000")
      refute has_element?(view, "#transfers li", "300")
    end

    test "by account, from a balance row; a second click clears it", %{view: view, bob: bob} do
      view |> element("#account-#{bob.id} a") |> render_click()
      assert_patch(view, ~p"/ledger?account=#{bob.id}")
      assert has_element?(view, "#account-#{bob.id}.selected")
      refute has_element?(view, "#transfers li", "1,000")

      view |> element("#account-#{bob.id} a") |> render_click()
      assert_patch(view, ~p"/ledger")
    end

    test "searching balances by name or tag", %{view: view, ana: ana, bob: bob} do
      view |> form("#balance-filters", %{q: "an"}) |> render_change()
      assert has_element?(view, "#account-#{ana.id}")
      refute has_element?(view, "#account-#{bob.id}")

      view |> form("#balance-filters", %{q: "zzz"}) |> render_change()
      assert render(view) =~ "No one matches."
    end

    test "a new transfer that doesn't match is left out", %{view: view, ana: ana, bob: bob} do
      view |> form("#transfer-filters", %{type: "deposit"}) |> render_change()
      {:ok, _} = transfer(%{from_id: bob.id, to_id: ana.id, amount: 77}, unique_key())
      refute has_element?(view, "#transfers li", "77")
    end
  end
end
