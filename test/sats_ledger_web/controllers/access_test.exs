defmodule SatsLedgerWeb.AccessTest do
  @moduledoc """
  Who may do what over HTTP: signing up and in, the wallet key, signed
  payments, admins, friends and agent keys.
  """
  use SatsLedgerWeb.ConnCase, async: true

  import SatsLedger.LedgerFixtures

  alias SatsLedger.{Auth, Ledger, Repo, Signing}
  alias SatsLedger.Auth.ApiKey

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
    test "every ledger route is 401; the price and signing in stay public", ctx do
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
        login = %{email: "x@y.z", password: "nope"}
        assert json_response(post(conn, ~p"/api/session", login), 401)
      end

      assert Ledger.balance(ctx.bob.id) == 0
    end

    # A signed token can outlive its account (a reset database). It must read
    # as signed out, a 401, so the wallet goes back to signing in.
    test "a session for an account that no longer exists is 401", _ctx do
      gone = account_fixture()
      conn = session_conn(gone)
      SatsLedger.Repo.delete!(gone)

      assert json_response(get(conn, ~p"/api/me"), 401)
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

    test "cannot read another account, or make reset links", ctx do
      assert json_response(get(ctx.alice_conn, ~p"/api/accounts/#{ctx.bob.id}"), 403)
      assert json_response(get(ctx.alice_conn, ~p"/api/accounts/#{ctx.bob.id}/entries"), 403)
      assert json_response(post(ctx.alice_conn, ~p"/api/accounts/#{ctx.bob.id}/reset_code"), 403)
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

  describe "signing up, signing in, and the wallet key" do
    @password "correct horse battery"

    defp register(attrs) do
      post(
        build_conn(),
        ~p"/api/register",
        Map.merge(%{name: "Carol", password: @password}, attrs)
      )
    end

    test "sign up, sign in, then register the key from the 12 words, once", _ctx do
      assert %{"token" => token, "account_id" => id} =
               json_response(register(%{email: "Carol@Example.com"}), 201)

      # The same email, in any case, cannot sign up twice.
      assert %{"errors" => %{"email" => _}} =
               json_response(register(%{email: "carol@example.com"}), 422)

      login = %{email: "CAROL@example.com", password: @password}

      assert %{"account_id" => ^id} =
               json_response(post(build_conn(), ~p"/api/session", login), 200)

      wrong = %{login | password: "not the password"}
      assert json_response(post(build_conn(), ~p"/api/session", wrong), 401)

      carol = with_key(build_conn(), token)

      assert %{"public_key" => nil, "set_up" => false} =
               json_response(get(carol, ~p"/api/me"), 200)

      {public_key, _} = :crypto.generate_key(:eddsa, :ed25519)
      body = %{public_key: b64(public_key)}
      assert %{"set_up" => true} = json_response(post(carol, ~p"/api/wallet_key", body), 200)

      # Once set, no one (someone who learned the password included) can swap it.
      {other, _} = :crypto.generate_key(:eddsa, :ed25519)
      assert json_response(post(carol, ~p"/api/wallet_key", %{public_key: b64(other)}), 409)
      assert %{"public_key" => pk} = json_response(get(carol, ~p"/api/me"), 200)
      assert pk == b64(public_key)
    end

    test "a short password, a bad email, or a bad invite is refused", _ctx do
      assert %{"errors" => %{"password" => _}} =
               json_response(register(%{email: "d@example.com", password: "short"}), 422)

      assert %{"errors" => %{"email" => _}} =
               json_response(register(%{email: "not an email"}), 422)

      assert %{"errors" => %{"detail" => "invalid_invite"}} =
               json_response(register(%{email: "e@example.com", invite: "forged"}), 422)
    end

    test "a session alone cannot pay: the payment needs the wallet key's signature", ctx do
      attrs = %{from_id: ctx.alice.id, to_id: ctx.bob.id, amount: 1}
      assert json_response(pay(ctx.alice_conn, attrs, "s-1"), 422)
      assert Ledger.balance(ctx.bob.id) == 0
    end

    test "an admin's reset link sets a new password, once", ctx do
      %{"account_id" => id} = json_response(register(%{email: "f@example.com"}), 201)
      admin = ctx.alice |> Ecto.Changeset.change(admin: true) |> SatsLedger.Repo.update!()

      %{"reset_url" => url} =
        json_response(post(session_conn(admin), ~p"/api/accounts/#{id}/reset_code"), 201)

      [_, code] = String.split(url, "#reset=")
      body = %{code: code, password: "a brand new password"}

      assert %{"account_id" => ^id} =
               json_response(post(build_conn(), ~p"/api/password_reset", body), 200)

      assert json_response(post(build_conn(), ~p"/api/password_reset", body), 422)

      login = %{email: "f@example.com", password: "a brand new password"}
      assert json_response(post(build_conn(), ~p"/api/session", login), 200)
    end
  end

  describe "agent keys" do
    # `lightning` is the Lightning limit the owner signs; nil leaves it out of the request.
    defp grant(account, name, limit, lightning \\ nil) do
      nonce = b64(:crypto.strong_rand_bytes(16))
      message = Signing.grant_message(account.id, name, limit, lightning || 0, nonce)

      body = %{
        name: name,
        daily_limit: limit,
        nonce: nonce,
        signature: b64(sign(account.id, message))
      }

      if lightning, do: Map.put(body, :lightning_daily_limit, lightning), else: body
    end

    test "the grant text is exactly what the wallet's keys.js signs" do
      assert Signing.grant_message(7, "claude", 500, 0, "n0nce") ==
               "sats_ledger agent grant v2\naccount:7\nname:claude\ndaily_limit:500\n" <>
                 "lightning_daily_limit:0\nnonce:n0nce"
    end

    test "a signed Lightning limit is stored and shown; none means no Lightning", ctx do
      conn = post(ctx.alice_conn, ~p"/api/agent_keys", grant(ctx.alice, "claude", 500, 500))
      assert %{"id" => id, "lightning_daily_limit" => 500} = json_response(conn, 201)
      assert Repo.get!(ApiKey, id).lightning_daily_limit == 500

      conn = post(ctx.alice_conn, ~p"/api/agent_keys", grant(ctx.alice, "plain", 500))
      assert %{"id" => id, "lightning_daily_limit" => nil} = json_response(conn, 201)
      assert Repo.get!(ApiKey, id).lightning_daily_limit == nil

      # A signed 0 is the same as none.
      conn = post(ctx.alice_conn, ~p"/api/agent_keys", grant(ctx.alice, "zero", 500, 0))
      assert %{"lightning_daily_limit" => nil} = json_response(conn, 201)

      %{"data" => keys} = json_response(get(ctx.alice_conn, ~p"/api/agent_keys"), 200)
      assert [nil, nil, 500] == Enum.map(keys, & &1["lightning_daily_limit"])
    end

    test "a Lightning limit the owner did not sign is refused", ctx do
      raised = %{grant(ctx.alice, "claude", 500, 500) | lightning_daily_limit: 5_000}
      conn = post(ctx.alice_conn, ~p"/api/agent_keys", raised)
      assert %{"errors" => %{"detail" => "invalid_signature"}} = json_response(conn, 422)

      # Added to a grant signed without Lightning: also not what the owner signed.
      added = Map.put(grant(ctx.alice, "claude", 500), :lightning_daily_limit, 500)
      assert json_response(post(ctx.alice_conn, ~p"/api/agent_keys", added), 422)

      negative = Map.put(grant(ctx.alice, "claude", 500), :lightning_daily_limit, -1)
      conn = post(ctx.alice_conn, ~p"/api/agent_keys", negative)
      assert %{"errors" => %{"detail" => "invalid_grant"}} = json_response(conn, 422)

      assert Auth.list_agent_keys(ctx.alice.id) == []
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
    test "asking by tag waits for them to accept; only then can either pay", ctx do
      carol = account_fixture(%{name: "carol"})
      carol_conn = session_conn(carol)

      conn = post(ctx.alice_conn, ~p"/api/friends", %{tag: "@" <> carol.tag})
      assert %{"id" => id, "status" => "requested"} = json_response(conn, 201)
      assert id == carol.id

      # Asking twice is still one request.
      assert json_response(post(ctx.alice_conn, ~p"/api/friends", %{tag: carol.tag}), 201)

      assert %{"outgoing" => [%{"id" => ^id}], "incoming" => []} =
               json_response(get(ctx.alice_conn, ~p"/api/friend_requests"), 200)

      alice_id = ctx.alice.id

      assert %{"incoming" => [%{"id" => ^alice_id}], "outgoing" => []} =
               json_response(get(carol_conn, ~p"/api/friend_requests"), 200)

      refute SatsLedger.Friends.friends?(alice_id, carol.id)

      attrs = signed(%{from_id: alice_id, to_id: carol.id, amount: 10}, "access-key")

      assert json_response(pay(ctx.alice_conn, attrs), 422)["errors"]["detail"] ==
               "not_a_friend"

      # Alice can't accept her own request; Carol can.
      assert json_response(post(ctx.alice_conn, ~p"/api/friend_requests/#{carol.id}/accept"), 404)

      assert %{"status" => "friends"} =
               json_response(post(carol_conn, ~p"/api/friend_requests/#{alice_id}/accept"), 200)

      assert SatsLedger.Friends.friends?(alice_id, carol.id)

      assert %{"incoming" => [], "outgoing" => []} =
               json_response(get(carol_conn, ~p"/api/friend_requests"), 200)

      assert %{"status" => "friends"} =
               json_response(post(ctx.alice_conn, ~p"/api/friends", %{tag: carol.tag}), 200)

      assert json_response(post(ctx.alice_conn, ~p"/api/friends", %{tag: "nobody#1"}), 404)
      assert json_response(post(ctx.alice_conn, ~p"/api/friends", %{tag: ctx.alice.tag}), 422)
    end

    test "asking someone who already asked you makes you friends", ctx do
      carol = account_fixture(%{name: "carol"})

      assert json_response(
               post(session_conn(carol), ~p"/api/friends", %{tag: ctx.alice.tag}),
               201
             )

      assert %{"status" => "friends"} =
               json_response(post(ctx.alice_conn, ~p"/api/friends", %{tag: carol.tag}), 200)

      assert SatsLedger.Friends.friends?(ctx.alice.id, carol.id)
    end

    test "a request can be declined by them or cancelled by you", ctx do
      carol = account_fixture(%{name: "carol"})
      post(ctx.alice_conn, ~p"/api/friends", %{tag: carol.tag})

      assert response(delete(session_conn(carol), ~p"/api/friend_requests/#{ctx.alice.id}"), 204)

      assert json_response(
               delete(session_conn(carol), ~p"/api/friend_requests/#{ctx.alice.id}"),
               404
             )

      post(ctx.alice_conn, ~p"/api/friends", %{tag: carol.tag})
      assert response(delete(ctx.alice_conn, ~p"/api/friend_requests/#{carol.id}"), 204)
      refute SatsLedger.Friends.friends?(ctx.alice.id, carol.id)
    end

    test "an invite is a sign-up link: whoever signs up with it is a friend", ctx do
      %{"invite_url" => url} = json_response(post(ctx.alice_conn, ~p"/api/invites"), 201)
      [_, token] = String.split(url, "#join=")

      assert %{"name" => "alice"} =
               json_response(get(build_conn(), ~p"/api/invites/#{token}"), 200)

      body = %{name: "Ana", email: "ana@example.com", password: "a long password", invite: token}
      %{"account_id" => id} = json_response(post(build_conn(), ~p"/api/register", body), 201)
      assert SatsLedger.Friends.friends?(ctx.alice.id, id)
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

    test "makes password reset links", ctx do
      assert %{"reset_url" => _} =
               json_response(
                 post(ctx.admin_wallet, ~p"/api/accounts/#{ctx.bob.id}/reset_code"),
                 201
               )
    end

    test "a wallet that is not an admin's, or an admin's agent, gets none of it", ctx do
      bob_wallet = session_conn(ctx.bob)
      assert json_response(get(bob_wallet, ~p"/api/accounts?scope=all"), 403)
      assert json_response(deposit(bob_wallet, ctx.external, ctx.bob, 5, "d-3", ctx.bob), 403)
      assert json_response(post(bob_wallet, ~p"/api/accounts/#{ctx.alice.id}/reset_code"), 403)

      agent = agent_conn(ctx.alice)
      assert json_response(get(agent, ~p"/api/accounts?scope=all"), 403)
      assert json_response(post(agent, ~p"/api/accounts/#{ctx.bob.id}/reset_code"), 403)
      assert Ledger.balance(ctx.bob.id) == 0
    end
  end
end
