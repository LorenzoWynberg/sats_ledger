defmodule SatsLedgerWeb.MCPControllerTest do
  # Not async: the pay_l402 tests use SatsLedger.FakeNode, one named process
  # shared by whichever test is running.
  use SatsLedgerWeb.ConnCase, async: false

  import SatsLedger.LedgerFixtures

  alias SatsLedger.{Auth, FakeNode, L402, Ledger, Repo}
  alias SatsLedger.Lightning.Payment

  # Every test speaks MCP as alice's agent: with an agent key alice granted.
  setup %{conn: conn} do
    external = external_account_fixture()
    alice = account_fixture(%{name: "alice"})
    bob = account_fixture(%{name: "bob"})
    make_friends([alice, bob])
    fund(external, alice, 1_000)

    %{
      admin: conn,
      conn: agent_conn(alice),
      external: external,
      alice: alice,
      bob: bob
    }
  end

  # Sends one JSON-RPC request to /mcp and returns the decoded reply.
  defp rpc(conn, method, params \\ %{}) do
    conn
    |> post(~p"/mcp", %{jsonrpc: "2.0", id: 1, method: method, params: params})
    |> json_response(200)
  end

  defp call_tool(conn, name, arguments) do
    %{"result" => result} = rpc(conn, "tools/call", %{name: name, arguments: arguments})
    result
  end

  describe "access" do
    test "needs a key", %{alice: alice} do
      conn = post(build_conn(), ~p"/mcp", %{jsonrpc: "2.0", id: 1, method: "ping"})
      assert json_response(conn, 401)
      assert Ledger.balance(alice.id) == 1_000
    end

    test "refuses an admin key or a wallet session: only agent keys", ctx do
      for conn <- [ctx.admin, session_conn(ctx.alice)] do
        conn = post(conn, ~p"/mcp", %{jsonrpc: "2.0", id: 1, method: "ping"})
        assert %{"error" => "MCP needs an agent key"} = json_response(conn, 403)
      end
    end

    test "refuses a browser request from another site", %{conn: conn} do
      conn =
        conn
        |> put_req_header("origin", "https://evil.example")
        |> post(~p"/mcp", %{jsonrpc: "2.0", id: 1, method: "ping"})

      assert json_response(conn, 403)
    end
  end

  test "initialize agrees on a protocol version and announces tools", %{conn: conn} do
    assert %{"id" => 1, "result" => result} =
             rpc(conn, "initialize", %{protocolVersion: "2025-06-18", capabilities: %{}})

    assert %{
             "protocolVersion" => "2025-06-18",
             "capabilities" => %{"tools" => %{}},
             "serverInfo" => %{"name" => "sats_ledger"}
           } = result
  end

  test "tools/list offers no way to pick the sender", %{conn: conn} do
    %{"result" => %{"tools" => tools}} = rpc(conn, "tools/list")

    assert Enum.map(tools, & &1["name"]) ==
             ~w(my_account my_payments list_friends add_friend invite_friend get_price send pay_l402)

    send_tool = Enum.find(tools, &(&1["name"] == "send"))
    refute Map.has_key?(send_tool["inputSchema"]["properties"], "from_id")
  end

  test "my_account is the key's own account, with what is left of today's limit", ctx do
    conn = agent_conn(ctx.alice, 700)
    call_tool(conn, "send", %{to_id: ctx.bob.id, amount: 200, idempotency_key: "lim-0"})

    assert %{
             "structuredContent" => %{
               "id" => id,
               "balance" => 800,
               "daily_limit" => %{"limit" => 700, "spent_today" => 200, "left_today" => 500}
             }
           } = call_tool(conn, "my_account", %{})

    assert id == ctx.alice.id
    # This key's grant does not cover Lightning.
    assert %{"structuredContent" => %{"lightning" => nil}} = call_tool(conn, "my_account", %{})
  end

  test "list_friends shows the caller and their friends, and only the caller's balance", ctx do
    stranger = account_fixture(%{name: "stranger"})
    %{"structuredContent" => %{"data" => accounts}} = call_tool(ctx.conn, "list_friends", %{})

    assert accounts == [
             %{
               "id" => ctx.alice.id,
               "name" => "alice",
               "tag" => ctx.alice.tag,
               "kind" => "user",
               "balance" => 1_000,
               "set_up" => true
             },
             %{
               "id" => ctx.bob.id,
               "name" => "bob",
               "tag" => ctx.bob.tag,
               "kind" => "user",
               "set_up" => true
             }
           ]

    refute Enum.any?(accounts, &(&1["id"] == stranger.id))
  end

  test "add_friend asks; once they accept, the agent can pay them", ctx do
    carol = account_fixture(%{name: "carol"})

    refused = call_tool(ctx.conn, "send", %{to_id: carol.id, amount: 10, idempotency_key: "s-1"})
    assert %{"isError" => true, "structuredContent" => %{"error" => "not_a_friend"}} = refused

    assert %{"isError" => false, "structuredContent" => %{"id" => id, "status" => "requested"}} =
             call_tool(ctx.conn, "add_friend", %{tag: String.upcase(carol.tag)})

    assert id == carol.id

    # Still not friends: Carol has to say yes.
    assert %{"isError" => true} =
             call_tool(ctx.conn, "send", %{to_id: carol.id, amount: 10, idempotency_key: "s-2"})

    {:ok, :friends} = SatsLedger.Friends.accept(carol.id, ctx.alice.id)

    assert %{"isError" => false} =
             call_tool(ctx.conn, "send", %{to_id: carol.id, amount: 10, idempotency_key: "s-3"})

    assert %{"isError" => true, "structuredContent" => %{"error" => "not_found"}} =
             call_tool(ctx.conn, "add_friend", %{tag: "nobody#0000"})
  end

  test "invite_friend gives a sign-up link; signing up with it makes a friend", ctx do
    assert %{"isError" => false, "structuredContent" => %{"invite_url" => url}} =
             call_tool(ctx.conn, "invite_friend", %{})

    [_, token] = String.split(url, "#join=")
    body = %{name: "Ana", email: "ana@example.com", password: "a long password", invite: token}
    %{"account_id" => id} = json_response(post(build_conn(), ~p"/api/register", body), 201)
    assert SatsLedger.Friends.friends?(ctx.alice.id, id)
  end

  describe "send" do
    test "pays from the key's account, once per key: a retry returns the same payment", ctx do
      args = %{to_id: ctx.bob.id, amount: 400, idempotency_key: "agent-1"}

      first = call_tool(ctx.conn, "send", args)

      assert %{"isError" => false, "structuredContent" => %{"id" => id, "replayed" => false}} =
               first

      assert first["structuredContent"]["from_id"] == ctx.alice.id

      retry = call_tool(ctx.conn, "send", args)

      assert %{"isError" => false, "structuredContent" => %{"id" => ^id, "replayed" => true}} =
               retry

      assert {Ledger.balance(ctx.alice.id), Ledger.balance(ctx.bob.id)} == {600, 400}

      assert %{"structuredContent" => %{"data" => [%{"id" => ^id} | _]}} =
               call_tool(ctx.conn, "my_payments", %{})
    end

    test "ignores a from_id smuggled into the arguments", ctx do
      bob_conn = agent_conn(ctx.bob)

      result =
        call_tool(bob_conn, "send", %{
          from_id: ctx.alice.id,
          to_id: ctx.alice.id,
          amount: 100,
          idempotency_key: "smuggle"
        })

      # Sent from bob (who has nothing), never from alice.
      assert %{"isError" => true, "structuredContent" => %{"error" => "insufficient_funds"}} =
               result

      assert Ledger.balance(ctx.alice.id) == 1_000
    end

    test "reports a failure as a tool error the model can read", ctx do
      result =
        call_tool(ctx.conn, "send", %{to_id: ctx.bob.id, amount: 5_000, idempotency_key: "a-2"})

      assert %{"isError" => true, "structuredContent" => %{"error" => "insufficient_funds"}} =
               result

      assert [%{"type" => "text", "text" => text}] = result["content"]
      assert text =~ "insufficient_funds"
    end

    test "stops at the daily limit the owner signed", ctx do
      conn = agent_conn(ctx.alice, 500)
      ok = call_tool(conn, "send", %{to_id: ctx.bob.id, amount: 500, idempotency_key: "d-1"})
      assert ok["isError"] == false

      over = call_tool(conn, "send", %{to_id: ctx.bob.id, amount: 1, idempotency_key: "d-2"})

      assert %{"isError" => true, "structuredContent" => %{"error" => "daily_limit_exceeded"}} =
               over

      # A retry of the payment already made is still answered: it is not new spending.
      retry = call_tool(conn, "send", %{to_id: ctx.bob.id, amount: 500, idempotency_key: "d-1"})
      assert %{"isError" => false, "structuredContent" => %{"replayed" => true}} = retry
    end

    test "requires an idempotency key", ctx do
      assert %{"isError" => true, "structuredContent" => %{"error" => "missing_idempotency_key"}} =
               call_tool(ctx.conn, "send", %{to_id: ctx.bob.id, amount: 1})
    end
  end

  describe "pay_l402" do
    @url "http://seller.test/btc"
    @invoice "lnbcrt1u1pseller"
    @macaroon "AgEEbHNhdAJCAAA"
    @hash "a1b2c3d4e5f60718293a4b5c6d7e8f90a1b2c3d4e5f60718293a4b5c6d7e8f90"
    @preimage "00ff00ff00ff00ff00ff00ff00ff00ff00ff00ff00ff00ff00ff00ff00ff00ff"

    # Alice's agent with a Lightning grant of 500 sats a day, a Lightning node
    # that pays a 100-sat invoice for a fee of 2 sats, and a seller behind
    # L402: an unpaid request gets a 402 challenge, a paid one gets the data.
    setup %{alice: alice} do
      lightning_account_fixture()
      {token, key} = agent_key_fixture(alice, 1_000_000, 500)

      FakeNode.start(
        invoices: %{
          @invoice => %{
            payment_hash: @hash,
            amount_msat: 100_000,
            expires_at: DateTime.add(DateTime.utc_now(), 3600),
            destination: "02seller"
          }
        },
        pay: {:succeeded, %{preimage: @preimage, fee_msat: 1_500}}
      )

      seller(&Req.Test.json(&1, %{"price" => 100_000}))

      %{ln_conn: with_key(build_conn(), token), ln_key: key}
    end

    defp seller(paid_response) do
      Req.Test.stub(L402, fn conn ->
        case Plug.Conn.get_req_header(conn, "authorization") do
          ["L402 " <> _token] ->
            paid_response.(conn)

          [] ->
            conn
            |> Plug.Conn.put_resp_header(
              "www-authenticate",
              ~s(L402 macaroon="#{@macaroon}", invoice="#{@invoice}")
            )
            |> Plug.Conn.send_resp(402, "Payment Required")
        end
      end)
    end

    defp pay(conn, args) do
      call_tool(conn, "pay_l402", Map.merge(%{url: @url, max_sats: 200}, args))
    end

    # Nothing was debited from alice and nothing was paid.
    defp assert_untouched(alice) do
      assert Ledger.balance(alice.id) == 1_000
      assert Repo.aggregate(Payment, :count) == 0
      assert FakeNode.calls() == []
    end

    test "is listed with url, max_sats and idempotency_key required", %{conn: conn} do
      %{"result" => %{"tools" => tools}} = rpc(conn, "tools/list")
      tool = Enum.find(tools, &(&1["name"] == "pay_l402"))

      assert Enum.sort(tool["inputSchema"]["required"]) == ~w(idempotency_key max_sats url)
      assert tool["inputSchema"]["properties"]["max_sats"]["minimum"] == 1
      assert tool["annotations"]["idempotentHint"] == true
    end

    test "pays the seller from the key's account and returns its response", ctx do
      result = pay(ctx.ln_conn, %{idempotency_key: "buy-1"})

      assert %{
               "isError" => false,
               "structuredContent" => %{
                 "status" => 200,
                 "body" => %{"price" => 100_000},
                 "paid_sat" => 100,
                 "fee_sat" => 2,
                 "payment" => "succeeded"
               }
             } = result

      assert Ledger.balance(ctx.alice.id) == 1_000 - 102
      assert FakeNode.calls() == [{@invoice, 10}]

      # A retry with the same key re-fetches with the stored token, paying nothing more.
      assert %{"isError" => false, "structuredContent" => %{"paid_sat" => 100}} =
               pay(ctx.ln_conn, %{idempotency_key: "buy-1"})

      assert FakeNode.calls() == [{@invoice, 10}]

      assert %{
               "structuredContent" => %{
                 "lightning" => %{"limit" => 500, "spent_today" => 102, "left_today" => 398}
               }
             } = call_tool(ctx.ln_conn, "my_account", %{})
    end

    test "a seller that refuses after payment gives back the proof of payment", ctx do
      seller(&Plug.Conn.send_resp(&1, 503, "down"))

      assert %{
               "isError" => true,
               "structuredContent" => %{
                 "error" => %{
                   "reason" => "seller_rejected",
                   "status" => 503,
                   "macaroon" => @macaroon,
                   "preimage" => @preimage
                 }
               }
             } = pay(ctx.ln_conn, %{idempotency_key: "buy-1"})
    end

    test "a paid body that is not text comes back base64-encoded", ctx do
      seller(&Plug.Conn.send_resp(&1, 200, <<0xFF, 0xD8, 0xFF>>))

      assert %{"isError" => false, "structuredContent" => %{"body" => %{"base64" => "/9j/"}}} =
               pay(ctx.ln_conn, %{idempotency_key: "buy-1"})
    end

    test "requires an idempotency key and a whole number of max_sats", ctx do
      assert %{"isError" => true, "structuredContent" => %{"error" => "missing_idempotency_key"}} =
               pay(ctx.ln_conn, %{})

      assert %{"isError" => true, "structuredContent" => %{"error" => "invalid_max_sats"}} =
               pay(ctx.ln_conn, %{max_sats: 0, idempotency_key: "k"})

      assert %{"isError" => true, "structuredContent" => %{"error" => "invalid_url"}} =
               pay(ctx.ln_conn, %{url: 7, idempotency_key: "k"})

      assert_untouched(ctx.alice)
    end

    test "a key whose grant does not cover Lightning cannot pay", ctx do
      assert %{"isError" => true, "structuredContent" => %{"error" => "lightning_not_allowed"}} =
               pay(ctx.conn, %{idempotency_key: "buy-1"})

      # Refused at the debit, so nothing left alice's account and the node paid
      # nothing. (The refusal itself is kept as a "failed" payment row, so a
      # retry gets the same answer.)
      assert Ledger.balance(ctx.alice.id) == 1_000
      assert FakeNode.calls() == []
    end

    test "a revoked key is refused before any debit", ctx do
      :ok = Auth.revoke_agent_key(ctx.alice.id, ctx.ln_key.id)

      conn =
        post(ctx.ln_conn, ~p"/mcp", %{
          jsonrpc: "2.0",
          id: 1,
          method: "tools/call",
          params: %{
            name: "pay_l402",
            arguments: %{url: @url, max_sats: 200, idempotency_key: "k"}
          }
        })

      assert json_response(conn, 401)
      assert_untouched(ctx.alice)
    end
  end

  test "an unknown tool or method is a JSON-RPC error", %{conn: conn} do
    assert %{"error" => %{"code" => -32602}} =
             rpc(conn, "tools/call", %{name: "drain_everything", arguments: %{}})

    assert %{"error" => %{"code" => -32601}} = rpc(conn, "resources/list")
  end

  test "a notification gets 202 and no body", %{conn: conn} do
    conn = post(conn, ~p"/mcp", %{jsonrpc: "2.0", method: "notifications/initialized"})
    assert response(conn, 202) == ""
  end

  test "a batch array is an invalid request", %{conn: conn} do
    conn =
      conn
      |> put_req_header("content-type", "application/json")
      |> post(~p"/mcp", Jason.encode!([%{jsonrpc: "2.0", id: 1, method: "ping"}]))

    assert %{"error" => %{"code" => -32600}} = json_response(conn, 200)
  end

  test "GET /mcp is 405: this server opens no stream", %{conn: conn} do
    assert response(get(conn, ~p"/mcp"), 405)
  end
end
