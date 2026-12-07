defmodule SatsLedgerWeb.PlaygroundControllerTest do
  use SatsLedgerWeb.ConnCase, async: true

  test "serves the wallet at / and the admin console at /admin, without a key" do
    assert html_response(get(build_conn(), ~p"/"), 200) =~ "Open your wallet"
    assert html_response(get(build_conn(), ~p"/admin"), 200) =~ "Admin sign in"
  end

  test "serves only the listed assets" do
    conn = get(build_conn(), ~p"/assets/keys.js")
    assert response(conn, 200) =~ "keyPairFromMnemonic"
    assert response(get(build_conn(), ~p"/assets/bip39-english.txt"), 200) =~ "abandon"
    assert response(get(build_conn(), ~p"/assets/wallet.html"), 404)
  end
end
