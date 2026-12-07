defmodule SatsLedgerWeb.PlaygroundControllerTest do
  use SatsLedgerWeb.ConnCase, async: true

  test "GET / serves the playground page as HTML", %{conn: conn} do
    conn = get(conn, ~p"/")

    assert html_response(conn, 200) =~ "sats_ledger playground"
  end
end
