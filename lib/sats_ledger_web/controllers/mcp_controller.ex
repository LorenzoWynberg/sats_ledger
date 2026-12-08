defmodule SatsLedgerWeb.MCPController do
  @moduledoc """
  MCP over HTTP at `/mcp`: the client POSTs one JSON-RPC message and gets the
  reply as JSON (see `SatsLedgerWeb.MCP`).

  The client sends `Authorization: Bearer <agent key>` (checked by the
  router's `:authenticated` pipeline). An agent key is made by an account's
  owner in their wallet, with a daily limit they sign. Admin keys and wallet
  sessions are refused here.
  """
  use SatsLedgerWeb, :controller

  alias SatsLedgerWeb.MCP

  def create(conn, params) do
    # Plug.Parsers puts a JSON body that is not an object (such as a batch
    # array, which this MCP version no longer allows) under "_json".
    message = Map.get(params, "_json", params)

    case {allowed_origin?(conn), conn.assigns.principal} do
      {false, _principal} ->
        conn |> put_status(:forbidden) |> json(%{error: "origin not allowed"})

      {true, {:agent, key}} ->
        case MCP.handle(message, key) do
          {:reply, reply} -> json(conn, reply)
          :no_reply -> send_resp(conn, :accepted, "")
        end

      # Only agent keys: each acts for one account, within a limit its owner
      # signed. An admin key or a wallet session would carry more power.
      {true, _principal} ->
        conn |> put_status(:forbidden) |> json(%{error: "MCP needs an agent key"})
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
