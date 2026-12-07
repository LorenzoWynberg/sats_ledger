defmodule SatsLedgerWeb.PlaygroundControllerTest do
  use SatsLedgerWeb.ConnCase, async: true

  test "serves the wallet at / and the admin console at /admin, without a key" do
    assert html_response(get(build_conn(), ~p"/"), 200) =~ "Sign in to your wallet"
    assert html_response(get(build_conn(), ~p"/admin"), 200) =~ "Admin sign in"
  end
end
