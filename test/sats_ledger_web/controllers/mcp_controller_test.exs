defmodule SatsLedgerWeb.MCPControllerTest do
  use SatsLedgerWeb.ConnCase, async: true

  import SatsLedger.LedgerFixtures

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

  test "initialize agrees on a protocol version and announces tools", %{conn: conn} do
    assert %{"id" => 1, "result" => result} =
             rpc(conn, "initialize", %{protocolVersion: "2025-06-18", capabilities: %{}})

    assert %{
             "protocolVersion" => "2025-06-18",
             "capabilities" => %{"tools" => %{}},
             "serverInfo" => %{"name" => "sats_ledger"}
           } = result
  end

  test "tools/list names every tool with an input schema", %{conn: conn} do
    %{"result" => %{"tools" => tools}} = rpc(conn, "tools/list")

    assert Enum.map(tools, & &1["name"]) ==
             ~w(list_accounts get_account list_entries get_price create_account transfer)

    assert Enum.all?(tools, &(&1["inputSchema"]["type"] == "object"))
  end

  describe "transfer tool" do
    setup do
      external = external_account_fixture()
      alice = account_fixture(%{name: "alice"})
      bob = account_fixture(%{name: "bob"})
      fund(external, alice, 1_000)
      %{external: external, alice: alice, bob: bob}
    end

    test "moves sats once per key: a retry returns the same transfer", ctx do
      args = %{from_id: ctx.alice.id, to_id: ctx.bob.id, amount: 400, idempotency_key: "agent-1"}

      first = call_tool(ctx.conn, "transfer", args)

      assert %{"isError" => false, "structuredContent" => %{"id" => id, "replayed" => false}} =
               first

      retry = call_tool(ctx.conn, "transfer", args)

      assert %{"isError" => false, "structuredContent" => %{"id" => ^id, "replayed" => true}} =
               retry

      assert %{"structuredContent" => %{"balance" => 600}} =
               call_tool(ctx.conn, "get_account", %{account_id: ctx.alice.id})
    end

    test "reports a failure as a tool error the model can read", ctx do
      result =
        call_tool(ctx.conn, "transfer", %{
          from_id: ctx.alice.id,
          to_id: ctx.bob.id,
          amount: 5_000,
          idempotency_key: "agent-2"
        })

      assert %{"isError" => true, "structuredContent" => %{"error" => "insufficient_funds"}} =
               result

      assert [%{"type" => "text", "text" => text}] = result["content"]
      assert text =~ "insufficient_funds"
    end

    test "refuses to send from the external account", ctx do
      result =
        call_tool(ctx.conn, "transfer", %{
          from_id: ctx.external.id,
          to_id: ctx.bob.id,
          amount: 1,
          idempotency_key: "agent-3"
        })

      assert %{"isError" => true, "structuredContent" => %{"error" => "deposits_not_allowed"}} =
               result

      assert SatsLedger.Ledger.balance(ctx.bob.id) == 0
    end

    test "requires an idempotency key", ctx do
      result =
        call_tool(ctx.conn, "transfer", %{from_id: ctx.alice.id, to_id: ctx.bob.id, amount: 1})

      assert %{"isError" => true, "structuredContent" => %{"error" => "missing_idempotency_key"}} =
               result
    end
  end

  test "create_account returns field errors as a tool error", %{conn: conn} do
    assert %{"isError" => true, "structuredContent" => %{"error" => %{"name" => [_]}}} =
             call_tool(conn, "create_account", %{})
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

  test "a browser request from another site is refused", %{conn: conn} do
    conn =
      conn
      |> put_req_header("origin", "https://evil.example")
      |> post(~p"/mcp", %{jsonrpc: "2.0", id: 1, method: "ping"})

    assert json_response(conn, 403)
  end

  test "GET /mcp is 405: this server opens no stream", %{conn: conn} do
    assert response(get(conn, ~p"/mcp"), 405)
  end
end
