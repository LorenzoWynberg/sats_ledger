defmodule SatsLedgerWeb.Plugs.Authenticate do
  @moduledoc """
  Requires `Authorization: Bearer <token>` and puts the caller in
  `conn.assigns.principal` (see `SatsLedger.Auth`). The token is either an
  `sk_` key (admin or agent) or a wallet's session token. Without a valid one
  the request stops here with 401.
  """
  import Plug.Conn
  import Phoenix.Controller, only: [json: 2]

  alias SatsLedger.Auth
  alias SatsLedgerWeb.Session

  def init(opts), do: opts

  def call(conn, _opts) do
    with ["Bearer " <> token] <- get_req_header(conn, "authorization"),
         {:ok, principal} <- authenticate(String.trim(token)) do
      assign(conn, :principal, principal)
    else
      _ ->
        conn
        |> put_resp_header("www-authenticate", ~s(Bearer realm="sats_ledger"))
        |> put_status(:unauthorized)
        |> json(%{errors: %{detail: "unauthorized"}})
        |> halt()
    end
  end

  defp authenticate("sk_" <> _ = token), do: Auth.authenticate_key(token)
  defp authenticate(token), do: Session.verify(token)
end
