defmodule SatsLedgerWeb.PlaygroundControllerTest do
  use SatsLedgerWeb.ConnCase, async: true

  test "serves the wallet at /; /admin leads to the wallet's admin tab" do
    assert html_response(get(build_conn(), ~p"/"), 200) =~ "Create your account"
    assert redirected_to(get(build_conn(), ~p"/admin")) == "/#/admin"
  end

  test "serves only the listed assets" do
    conn = get(build_conn(), ~p"/assets/keys.js")
    assert response(conn, 200) =~ "keyPairFromMnemonic"
    assert response(get(build_conn(), ~p"/assets/bip39-english.txt"), 200) =~ "abandon"
    assert response(get(build_conn(), ~p"/assets/wallet.html"), 404)
  end
end
