defmodule SatsLedgerWeb.LedgerLiveTest do
  # Not async: the LiveView runs in its own process, which shares this
  # test's sandboxed database connection only in shared mode.
  use SatsLedgerWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import SatsLedger.LedgerFixtures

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
