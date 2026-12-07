defmodule SatsLedgerWeb.AccessTest do
  @moduledoc "What each kind of API key may and may not do over HTTP."
  use SatsLedgerWeb.ConnCase, async: true

  import SatsLedger.LedgerFixtures

  alias SatsLedger.{Auth, Ledger}

  setup %{conn: admin} do
    external = external_account_fixture()
    alice = account_fixture(%{name: "alice"})
    bob = account_fixture(%{name: "bob"})
    fund(external, alice, 1_000)

    %{
      admin: admin,
      alice_conn: with_key(build_conn(), account_token(alice)),
      external: external,
      alice: alice,
      bob: bob
    }
  end

  defp pay(conn, attrs, key \\ "access-key") do
    conn |> put_req_header("idempotency-key", key) |> post(~p"/api/transfers", attrs)
  end

  describe "without a valid key" do
    test "every ledger route is 401, the price stays public", ctx do
      for conn <- [build_conn(), with_key(build_conn(), "sk_not-a-real-key")] do
        assert json_response(get(conn, ~p"/api/accounts"), 401)
        assert json_response(get(conn, ~p"/api/accounts/#{ctx.alice.id}"), 401)

        assert json_response(
                 pay(conn, %{from_id: ctx.alice.id, to_id: ctx.bob.id, amount: 1}),
                 401
               )

        refute get(conn, ~p"/api/price").status == 401
      end

      assert Ledger.balance(ctx.bob.id) == 0
    end

    test "a revoked key stops working", ctx do
      {:ok, token, key} = Auth.create_key("to revoke", ctx.alice.id)
      assert json_response(get(with_key(build_conn(), token), ~p"/api/accounts"), 200)

      :ok = Auth.revoke_key(key.id)
      assert json_response(get(with_key(build_conn(), token), ~p"/api/accounts"), 401)
    end
  end

  describe "an account key" do
    test "sends from its own account", ctx do
      conn = pay(ctx.alice_conn, %{from_id: ctx.alice.id, to_id: ctx.bob.id, amount: 300})
      assert json_response(conn, 201)
      assert Ledger.balance(ctx.bob.id) == 300
    end

    test "cannot send from another account, or deposit", ctx do
      bob_conn = with_key(build_conn(), account_token(ctx.bob))

      steal = pay(bob_conn, %{from_id: ctx.alice.id, to_id: ctx.bob.id, amount: 300}, "steal")
      assert %{"errors" => %{"detail" => "forbidden"}} = json_response(steal, 403)

      mint = pay(bob_conn, %{from_id: ctx.external.id, to_id: ctx.bob.id, amount: 300}, "mint")
      assert json_response(mint, 403)

      assert {Ledger.balance(ctx.alice.id), Ledger.balance(ctx.bob.id)} == {1_000, 0}
    end

    test "sees every name but only its own balance", ctx do
      %{"data" => accounts} = json_response(get(ctx.alice_conn, ~p"/api/accounts"), 200)

      assert Enum.find(accounts, &(&1["id"] == ctx.alice.id))["balance"] == 1_000
      refute Map.has_key?(Enum.find(accounts, &(&1["id"] == ctx.bob.id)), "balance")
    end

    test "cannot read another account or its entries", ctx do
      assert json_response(get(ctx.alice_conn, ~p"/api/accounts/#{ctx.bob.id}"), 403)
      assert json_response(get(ctx.alice_conn, ~p"/api/accounts/#{ctx.bob.id}/entries"), 403)
      assert json_response(get(ctx.alice_conn, ~p"/api/accounts/#{ctx.alice.id}"), 200)
    end

    test "lists only its own transfers, whatever account_id it asks for", ctx do
      conn = get(ctx.alice_conn, ~p"/api/transfers?account_id=#{ctx.bob.id}")
      %{"data" => transfers} = json_response(conn, 200)

      assert transfers != []
      assert Enum.all?(transfers, &(ctx.alice.id in [&1["from_id"], &1["to_id"]]))
    end

    test "cannot create accounts or issue keys", ctx do
      assert json_response(post(ctx.alice_conn, ~p"/api/accounts", %{name: "eve"}), 403)
      assert json_response(post(ctx.alice_conn, ~p"/api/accounts/#{ctx.alice.id}/keys"), 403)
    end
  end

  describe "an admin key" do
    test "deposits and issues an account key that works", ctx do
      deposit = pay(ctx.admin, %{from_id: ctx.external.id, to_id: ctx.bob.id, amount: 50})
      assert json_response(deposit, 201)

      conn = post(ctx.admin, ~p"/api/accounts/#{ctx.bob.id}/keys", %{name: "bob's phone"})
      assert %{"token" => "sk_" <> _ = token, "account_id" => bob_id} = json_response(conn, 201)
      assert bob_id == ctx.bob.id

      bob_conn = with_key(build_conn(), token)

      assert %{"balance" => 50} =
               json_response(get(bob_conn, ~p"/api/accounts/#{ctx.bob.id}"), 200)
    end

    test "cannot issue a key for the external account", ctx do
      conn = post(ctx.admin, ~p"/api/accounts/#{ctx.external.id}/keys")
      assert %{"errors" => %{"detail" => "not_a_user_account"}} = json_response(conn, 422)
    end
  end
end
