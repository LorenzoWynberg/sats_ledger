defmodule SatsLedgerWeb.AccessTest do
  @moduledoc """
  Who may do what over HTTP: setting up a wallet, signing in, signed payments,
  admin keys and agent keys.
  """
  use SatsLedgerWeb.ConnCase, async: true

  import SatsLedger.LedgerFixtures

  alias SatsLedger.{Auth, Ledger, Signing}

  setup %{conn: admin} do
    external = external_account_fixture()
    alice = account_fixture(%{name: "alice"})
    bob = account_fixture(%{name: "bob"})
    make_friends([alice, bob])
    fund(external, alice, 1_000)

    %{admin: admin, alice_conn: session_conn(alice), external: external, alice: alice, bob: bob}
  end

  defp b64(bytes), do: Base.url_encode64(bytes, padding: false)

  defp pay(conn, attrs, key \\ "access-key") do
    conn |> put_req_header("idempotency-key", key) |> post(~p"/api/transfers", attrs)
  end

  # A payment body signed by the sender's (test) key, as the wallet makes it.
  defp signed(%{from_id: from, to_id: to, amount: amount} = attrs, key) do
    Map.put(attrs, :signature, b64(sign(from, Signing.payment_message(from, to, amount, key))))
  end

  describe "without a valid token" do
    test "every ledger route is 401; the price and the sign-in steps stay public", ctx do
      for conn <- [
            build_conn(),
            with_key(build_conn(), "sk_not-a-real-key"),
            with_key(build_conn(), "forged")
          ] do
        assert json_response(get(conn, ~p"/api/accounts"), 401)
        assert json_response(get(conn, ~p"/api/accounts/#{ctx.alice.id}"), 401)

        assert json_response(
                 pay(conn, %{from_id: ctx.alice.id, to_id: ctx.bob.id, amount: 1}),
                 401
               )

        refute get(conn, ~p"/api/price").status == 401
        assert %{"challenge" => _} = json_response(get(conn, ~p"/api/session/challenge"), 200)
      end

      assert Ledger.balance(ctx.bob.id) == 0
    end
  end

  describe "a wallet (signed-in person)" do
    test "sends a payment it signed", ctx do
      attrs = %{from_id: ctx.alice.id, to_id: ctx.bob.id, amount: 300}
      assert json_response(pay(ctx.alice_conn, signed(attrs, "p-1"), "p-1"), 201)
      assert Ledger.balance(ctx.bob.id) == 300
    end

    test "cannot send without a signature, or with one for a different payment", ctx do
      attrs = %{from_id: ctx.alice.id, to_id: ctx.bob.id, amount: 300}

      assert %{"errors" => %{"detail" => "invalid_signature"}} =
               json_response(pay(ctx.alice_conn, attrs, "p-2"), 422)

      # Signed for 300, sent for 900.
      tampered = Map.put(signed(attrs, "p-3"), :amount, 900)
      assert json_response(pay(ctx.alice_conn, tampered, "p-3"), 422)

      # A signature is bound to its idempotency key, so it cannot be reused for another payment.
      assert json_response(pay(ctx.alice_conn, signed(attrs, "p-4"), "p-5"), 422)

      assert Ledger.balance(ctx.bob.id) == 0
    end

    test "sees only itself and its friends, and only its own balance", ctx do
      stranger = account_fixture(%{name: "stranger"})
      %{"data" => accounts} = json_response(get(ctx.alice_conn, ~p"/api/accounts"), 200)

      assert Enum.map(accounts, & &1["id"]) == [ctx.alice.id, ctx.bob.id]
      assert Enum.find(accounts, &(&1["id"] == ctx.alice.id))["balance"] == 1_000
      refute Map.has_key?(Enum.find(accounts, &(&1["id"] == ctx.bob.id)), "balance")

      # And cannot pay a stranger, even with a valid signature.
      attrs = %{from_id: ctx.alice.id, to_id: stranger.id, amount: 1}

      assert %{"errors" => %{"detail" => "not_a_friend"}} =
               json_response(pay(ctx.alice_conn, signed(attrs, "st-1"), "st-1"), 422)
    end

    test "cannot read another account, create accounts, or get setup codes", ctx do
      assert json_response(get(ctx.alice_conn, ~p"/api/accounts/#{ctx.bob.id}"), 403)
      assert json_response(get(ctx.alice_conn, ~p"/api/accounts/#{ctx.bob.id}/entries"), 403)
      assert json_response(post(ctx.alice_conn, ~p"/api/accounts", %{name: "eve"}), 403)
      assert json_response(post(ctx.alice_conn, ~p"/api/accounts/#{ctx.bob.id}/setup_code"), 403)
    end

    test "lists only its own transfers, whatever account_id it asks for", ctx do
      conn = get(ctx.alice_conn, ~p"/api/transfers?account_id=#{ctx.bob.id}")
      %{"data" => transfers} = json_response(conn, 200)

      assert transfers != []
      assert Enum.all?(transfers, &(ctx.alice.id in [&1["from_id"], &1["to_id"]]))
    end
  end

  describe "an admin key" do
    test "deposits", ctx do
      deposit = pay(ctx.admin, %{from_id: ctx.external.id, to_id: ctx.bob.id, amount: 50})
      assert json_response(deposit, 201)
      assert Ledger.balance(ctx.bob.id) == 50
    end

    test "cannot send from anyone's account", ctx do
      conn = pay(ctx.admin, %{from_id: ctx.alice.id, to_id: ctx.bob.id, amount: 50})
      assert %{"errors" => %{"detail" => "forbidden"}} = json_response(conn, 403)
      assert Ledger.balance(ctx.alice.id) == 1_000
    end
  end

  describe "setting up a wallet and signing in" do
    test "a setup code registers the person's key once; then they sign in by signature", ctx do
      %{"id" => id} = json_response(post(ctx.admin, ~p"/api/accounts", %{name: "carol"}), 201)

      %{"setup_code" => code} =
        json_response(post(ctx.admin, ~p"/api/accounts/#{id}/setup_code"), 201)

      {public_key, private_key} = :crypto.generate_key(:eddsa, :ed25519)
      body = %{setup_code: code, public_key: b64(public_key)}

      assert %{"account_id" => ^id} = json_response(post(build_conn(), ~p"/api/setup", body), 200)

      # The code is used up, and no new one can be issued: no one can swap the key.
      assert json_response(post(build_conn(), ~p"/api/setup", body), 422)
      assert json_response(post(ctx.admin, ~p"/api/accounts/#{id}/setup_code"), 409)

      %{"challenge" => challenge} =
        json_response(get(build_conn(), ~p"/api/session/challenge"), 200)

      sig =
        :crypto.sign(:eddsa, :none, Signing.sign_in_message(challenge), [private_key, :ed25519])

      sign_in = %{public_key: b64(public_key), challenge: challenge, signature: b64(sig)}
      %{"token" => token} = json_response(post(build_conn(), ~p"/api/session", sign_in), 200)

      assert %{"name" => "carol", "balance" => 0} =
               json_response(get(with_key(build_conn(), token), ~p"/api/accounts/#{id}"), 200)
    end

    test "signing in fails with the wrong key or a challenge the server did not issue", ctx do
      %{"challenge" => challenge} =
        json_response(get(build_conn(), ~p"/api/session/challenge"), 200)

      {_public_key, private_key} = :crypto.generate_key(:eddsa, :ed25519)
      {alice_public, _} = key_pair(ctx.alice.id)

      wrong_key =
        :crypto.sign(:eddsa, :none, Signing.sign_in_message(challenge), [private_key, :ed25519])

      body = %{public_key: b64(alice_public), challenge: challenge, signature: b64(wrong_key)}
      assert json_response(post(build_conn(), ~p"/api/session", body), 401)

      made_up = "not-a-server-challenge"
      sig = sign(ctx.alice.id, Signing.sign_in_message(made_up))
      body = %{public_key: b64(alice_public), challenge: made_up, signature: b64(sig)}
      assert json_response(post(build_conn(), ~p"/api/session", body), 401)
    end
  end

  describe "agent keys" do
    defp grant(account, name, limit) do
      nonce = b64(:crypto.strong_rand_bytes(16))
      sig = sign(account.id, Signing.grant_message(account.id, name, limit, nonce))
      %{name: name, daily_limit: limit, nonce: nonce, signature: b64(sig)}
    end

    test "the owner's wallet creates one with a signed limit; the agent spends within it", ctx do
      conn = post(ctx.alice_conn, ~p"/api/agent_keys", grant(ctx.alice, "claude", 500))
      assert %{"token" => "sk_" <> _ = token, "daily_limit" => 500} = json_response(conn, 201)
      agent = with_key(build_conn(), token)

      assert json_response(
               pay(agent, %{from_id: ctx.alice.id, to_id: ctx.bob.id, amount: 400}, "a-1"),
               201
             )

      over = pay(agent, %{from_id: ctx.alice.id, to_id: ctx.bob.id, amount: 101}, "a-2")
      assert %{"errors" => %{"detail" => "daily_limit_exceeded"}} = json_response(over, 422)

      assert Ledger.balance(ctx.bob.id) == 400
    end

    test "a grant the owner did not sign is refused, and only a wallet may create one", ctx do
      forged = %{grant(ctx.alice, "claude", 500) | daily_limit: 5_000_000}
      assert json_response(post(ctx.alice_conn, ~p"/api/agent_keys", forged), 422)

      assert json_response(post(ctx.admin, ~p"/api/agent_keys", grant(ctx.alice, "x", 1)), 403)

      assert json_response(
               post(agent_conn(ctx.alice), ~p"/api/agent_keys", grant(ctx.alice, "x", 1)),
               403
             )
    end

    test "an agent cannot send from another account", ctx do
      agent = agent_conn(ctx.bob)
      conn = pay(agent, %{from_id: ctx.alice.id, to_id: ctx.bob.id, amount: 1})
      assert json_response(conn, 403)
      assert Ledger.balance(ctx.alice.id) == 1_000
    end

    test "the owner lists and revokes them; a revoked key stops working", ctx do
      {token, key} = agent_key_fixture(ctx.alice)

      %{"data" => [%{"id" => id}]} = json_response(get(ctx.alice_conn, ~p"/api/agent_keys"), 200)
      assert id == key.id

      # Someone else's wallet cannot revoke it.
      assert json_response(delete(session_conn(ctx.bob), ~p"/api/agent_keys/#{key.id}"), 404)

      assert response(delete(ctx.alice_conn, ~p"/api/agent_keys/#{key.id}"), 204)
      assert json_response(get(with_key(build_conn(), token), ~p"/api/accounts"), 401)
      assert Auth.list_agent_keys(ctx.alice.id) == []
    end
  end

  describe "friends and profile" do
    test "adds a friend by tag; both then see each other", ctx do
      carol = account_fixture(%{name: "carol"})

      conn = post(ctx.alice_conn, ~p"/api/friends", %{tag: "@" <> carol.tag})
      assert %{"id" => id, "tag" => tag} = json_response(conn, 201)
      assert {id, tag} == {carol.id, carol.tag}

      %{"data" => carols} = json_response(get(session_conn(carol), ~p"/api/accounts"), 200)
      assert ctx.alice.id in Enum.map(carols, & &1["id"])

      assert json_response(post(ctx.alice_conn, ~p"/api/friends", %{tag: "nobody#1"}), 404)
      assert json_response(post(ctx.alice_conn, ~p"/api/friends", %{tag: ctx.alice.tag}), 422)
    end

    test "invites someone new: a friend from the start, with a setup link", ctx do
      conn = post(ctx.alice_conn, ~p"/api/invites", %{name: "Ana"})

      assert %{"account" => %{"id" => id, "tag" => "ana#" <> _}, "setup_url" => url} =
               json_response(conn, 201)

      assert url =~ "/#setup="
      assert SatsLedger.Friends.friends?(ctx.alice.id, id)
      assert json_response(post(ctx.alice_conn, ~p"/api/invites", %{}), 422)
    end

    test "renames itself; the tag stays", ctx do
      conn = patch(ctx.alice_conn, ~p"/api/me", %{name: "Alice L."})
      assert %{"name" => "Alice L.", "tag" => tag} = json_response(conn, 200)
      assert tag == ctx.alice.tag

      assert %{"name" => "Alice L.", "balance" => 1_000} =
               json_response(get(ctx.alice_conn, ~p"/api/me"), 200)
    end

    test "an admin key acts for no account, so has no friends or profile", ctx do
      assert json_response(get(ctx.admin, ~p"/api/me"), 403)
      assert json_response(post(ctx.admin, ~p"/api/invites", %{name: "x"}), 403)
    end
  end

  describe "an admin's wallet" do
    setup ctx do
      admin = ctx.alice |> Ecto.Changeset.change(admin: true) |> SatsLedger.Repo.update!()
      %{admin_wallet: session_conn(admin)}
    end

    defp deposit(conn, external, to, amount, key, signer) do
      sig = b64(sign(signer.id, Signing.payment_message(external.id, to.id, amount, key)))
      pay(conn, %{from_id: external.id, to_id: to.id, amount: amount, signature: sig}, key)
    end

    test "sees everyone and every balance, and says so in /api/me", ctx do
      stranger = account_fixture(%{name: "stranger"})
      %{"data" => all} = json_response(get(ctx.admin_wallet, ~p"/api/accounts?scope=all"), 200)
      assert stranger.id in Enum.map(all, & &1["id"])
      assert Enum.all?(all, &Map.has_key?(&1, "balance"))

      assert %{"admin" => true} = json_response(get(ctx.admin_wallet, ~p"/api/me"), 200)
      assert %{"admin" => false} = json_response(get(session_conn(ctx.bob), ~p"/api/me"), 200)
    end

    test "makes deposits it signed; an unsigned or forged one is refused", ctx do
      assert json_response(
               deposit(ctx.admin_wallet, ctx.external, ctx.bob, 70, "d-1", ctx.alice),
               201
             )

      assert Ledger.balance(ctx.bob.id) == 70

      # Signed by someone else's key: a stolen session alone cannot mint sats.
      assert %{"errors" => %{"detail" => "invalid_signature"}} =
               json_response(
                 deposit(ctx.admin_wallet, ctx.external, ctx.bob, 70, "d-2", ctx.bob),
                 422
               )

      assert Ledger.balance(ctx.bob.id) == 70
    end

    test "adds people and makes setup links", ctx do
      %{"id" => id} =
        json_response(post(ctx.admin_wallet, ~p"/api/accounts", %{name: "dora"}), 201)

      assert %{"setup_code" => _} =
               json_response(post(ctx.admin_wallet, ~p"/api/accounts/#{id}/setup_code"), 201)
    end

    test "a wallet that is not an admin's, or an admin's agent, gets none of it", ctx do
      bob_wallet = session_conn(ctx.bob)
      assert json_response(get(bob_wallet, ~p"/api/accounts?scope=all"), 403)
      assert json_response(deposit(bob_wallet, ctx.external, ctx.bob, 5, "d-3", ctx.bob), 403)
      assert json_response(post(bob_wallet, ~p"/api/accounts", %{name: "x"}), 403)

      agent = agent_conn(ctx.alice)
      assert json_response(get(agent, ~p"/api/accounts?scope=all"), 403)
      assert json_response(post(agent, ~p"/api/accounts", %{name: "x"}), 403)
      assert Ledger.balance(ctx.bob.id) == 0
    end
  end
end
