defmodule SatsLedgerWeb.MCP do
  @moduledoc """
  The ledger as an MCP (Model Context Protocol) server, so an AI agent such as
  Claude can read balances and move sats the same way a REST client does.

  MCP is JSON-RPC 2.0: each request is `{"jsonrpc": "2.0", "id": 1, "method":
  ..., "params": ...}` and gets a response with the same `id` and either a
  `result` or an `error`. A message with no `id` is a notification and gets no
  response. This module only maps one decoded message to one reply;
  `SatsLedgerWeb.MCPController` carries it over HTTP ("Streamable HTTP"
  transport, answering with plain JSON, never a stream).

  The caller is identified by an account key (see `SatsLedgerWeb.MCPController`),
  and every tool acts for that account.

  The server is stateless: no session is kept between requests, which is all
  a set of tools over a database needs.
  """

  alias SatsLedgerWeb.MCP.Tools

  # Newest first. A client asking for one of these gets it back; anything else
  # gets the newest, and the client decides whether it can speak that.
  @protocol_versions ["2025-11-25", "2025-06-18", "2025-03-26"]

  # JSON-RPC error codes.
  @invalid_request -32600
  @method_not_found -32601
  @invalid_params -32602

  @doc """
  Handles one JSON-RPC message for the account `key` belongs to. Returns `{:reply, map}` for a request, or
  `:no_reply` for a notification (such as `notifications/initialized`).
  """
  @spec handle(map(), SatsLedger.Auth.ApiKey.t()) :: {:reply, map()} | :no_reply
  def handle(%{"jsonrpc" => "2.0", "id" => id, "method" => method} = message, key) do
    case dispatch(method, Map.get(message, "params", %{}), key) do
      {:ok, result} -> {:reply, %{jsonrpc: "2.0", id: id, result: result}}
      {:error, code, text} -> {:reply, error(id, code, text)}
    end
  end

  def handle(%{"jsonrpc" => "2.0", "method" => _notification}, _key), do: :no_reply

  def handle(_other, _key),
    do: {:reply, error(nil, @invalid_request, "Not a JSON-RPC 2.0 message")}

  defp dispatch("initialize", params, _key) do
    requested = params["protocolVersion"]
    version = if requested in @protocol_versions, do: requested, else: hd(@protocol_versions)

    {:ok,
     %{
       protocolVersion: version,
       capabilities: %{tools: %{}},
       serverInfo: %{name: "sats_ledger", version: app_version()},
       instructions:
         "A double-entry ledger of sats. Amounts are whole sats (integers). " <>
           "You act for one account: send moves sats out of it. " <>
           "Every send needs an idempotency_key: reuse it only to retry the same payment."
     }}
  end

  defp dispatch("ping", _params, _key), do: {:ok, %{}}

  defp dispatch("tools/list", _params, _key), do: {:ok, %{tools: Tools.list()}}

  defp dispatch("tools/call", %{"name" => name} = params, key) do
    if Tools.exists?(name) do
      {:ok, tool_result(Tools.call(name, Map.get(params, "arguments") || %{}, key))}
    else
      {:error, @invalid_params, "Unknown tool: #{name}"}
    end
  end

  defp dispatch("tools/call", _params, _key), do: {:error, @invalid_params, "Missing tool name"}

  defp dispatch(method, _params, _key),
    do: {:error, @method_not_found, "Method not found: #{method}"}

  # A tool's own failure (not enough funds, unknown account) is a normal
  # result with isError: true, not a JSON-RPC error: the model reads it and
  # can correct itself. JSON-RPC errors are for a malformed call.
  # The data goes in twice: as text for any client, and as
  # structuredContent for clients that read JSON directly.
  defp tool_result({:ok, data}) do
    %{content: [text(data)], structuredContent: data, isError: false}
  end

  defp tool_result({:error, reason}) do
    data = %{error: if(is_atom(reason), do: Atom.to_string(reason), else: reason)}
    %{content: [text(data)], structuredContent: data, isError: true}
  end

  defp text(data), do: %{type: "text", text: Jason.encode!(data)}

  defp error(id, code, message) do
    %{jsonrpc: "2.0", id: id, error: %{code: code, message: message}}
  end

  defp app_version, do: to_string(Application.spec(:sats_ledger, :vsn))
end
