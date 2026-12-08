defmodule SatsLedgerWeb.AccountControllerTest do
  use SatsLedgerWeb.ConnCase, async: true

  import SatsLedger.LedgerFixtures

  describe "POST /api/accounts" do
    test "creates a user account with a zero balance", %{conn: conn} do
      conn = post(conn, ~p"/api/accounts", %{name: "alice", kind: "external"})

      assert %{"id" => id, "name" => "alice", "kind" => "user", "balance" => 0, "set_up" => false} =
               json_response(conn, 201)

      assert is_integer(id)
    end

    test "returns 422 with field errors without a name", %{conn: conn} do
      conn = post(conn, ~p"/api/accounts", %{})
      assert %{"errors" => %{"name" => ["can't be blank"]}} = json_response(conn, 422)
    end
  end

  describe "GET /api/accounts" do
    test "lists every account with its balance, including ones with no entries", %{conn: conn} do
      external = external_account_fixture()
      alice = account_fixture(%{name: "alice"})
      bob = account_fixture(%{name: "bob"})
      fund(external, alice, 500)

      assert %{"data" => data} = json_response(get(conn, ~p"/api/accounts"), 200)

      assert data == [
               %{
                 "id" => external.id,
                 "name" => "external",
                 "tag" => nil,
                 "kind" => "external",
                 "balance" => -500,
                 "set_up" => false
               },
               %{
                 "id" => alice.id,
                 "name" => "alice",
                 "tag" => alice.tag,
                 "kind" => "user",
                 "balance" => 500,
                 "set_up" => true
               },
               %{
                 "id" => bob.id,
                 "name" => "bob",
                 "tag" => bob.tag,
                 "kind" => "user",
                 "balance" => 0,
                 "set_up" => true
               }
             ]
    end
  end

  describe "GET /api/accounts/:id" do
    test "returns the account with its balance as integer sats", %{conn: conn} do
      account = account_fixture(%{name: "alice"})
      fund(external_account_fixture(), account, 2_100_000_000_000_000)

      conn = get(conn, ~p"/api/accounts/#{account.id}")

      assert json_response(conn, 200) == %{
               "id" => account.id,
               "name" => "alice",
               "tag" => account.tag,
               "kind" => "user",
               "balance" => 2_100_000_000_000_000,
               "set_up" => true
             }
    end

    test "returns 404 for an unknown or malformed id", %{conn: conn} do
      assert json_response(get(conn, ~p"/api/accounts/0"), 404)
      assert json_response(get(conn, ~p"/api/accounts/abc"), 404)
    end
  end
end
