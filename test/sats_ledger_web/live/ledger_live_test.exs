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
    assert html =~ "All entries sum to zero"
    assert has_element?(view, "#account-#{ana.id}.flash")
  end
end
