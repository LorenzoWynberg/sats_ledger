defmodule SatsLedgerWeb.MCPController do
  @moduledoc """
  MCP over HTTP at `/mcp`: the client POSTs one JSON-RPC message and gets the
  reply as JSON (see `SatsLedgerWeb.MCP`).

  The client sends `Authorization: Bearer <account key>` (checked by the
  router's `:api_key` pipeline). Admin keys are refused: an agent should hold
  the keys to one account, never to all of them.
  """
  use SatsLedgerWeb, :controller

  alias SatsLedger.Auth
  alias SatsLedgerWeb.MCP

  def create(conn, params) do
    # Plug.Parsers puts a JSON body that is not an object (such as a batch
    # array, which this MCP version no longer allows) under "_json".
    message = Map.get(params, "_json", params)

    key = conn.assigns.api_key

    cond do
      not allowed_origin?(conn) ->
        conn |> put_status(:forbidden) |> json(%{error: "origin not allowed"})

      # An agent acts for one account; an admin key would give it every account.
      Auth.admin?(key) ->
        conn
        |> put_status(:forbidden)
        |> json(%{error: "MCP needs an account key, not an admin key"})

      true ->
        case MCP.handle(message, key) do
          {:reply, reply} -> json(conn, reply)
          :no_reply -> send_resp(conn, :accepted, "")
        end
    end
  end

  # This server does not push messages to the client, so there is no stream
  # to open with GET; the MCP spec answers that with 405.
  def stream(conn, _params) do
    conn |> put_resp_header("allow", "POST") |> send_resp(:method_not_allowed, "")
  end

  # The MCP spec asks servers to check Origin: without it, a web page the user
  # visits could make their browser call this server ("DNS rebinding").
  # Agents and CLI clients send no Origin and are let through; a browser is
  # only let through from this same host.
  defp allowed_origin?(conn) do
    case get_req_header(conn, "origin") do
      [] -> true
      [origin | _] -> URI.parse(origin).host in ["localhost", "127.0.0.1", conn.host]
    end
  end
end
