defmodule SatsLedgerWeb.Plugs.RequireApiKey do
  @moduledoc """
  Requires `Authorization: Bearer <api key>` and puts the key in
  `conn.assigns.api_key`. Without a valid key the request stops here with 401.
  """
  import Plug.Conn
  import Phoenix.Controller, only: [json: 2]

  alias SatsLedger.Auth

  def init(opts), do: opts

  def call(conn, _opts) do
    with ["Bearer " <> token] <- get_req_header(conn, "authorization"),
         {:ok, key} <- Auth.authenticate(String.trim(token)) do
      assign(conn, :api_key, key)
    else
      _ ->
        conn
        |> put_resp_header("www-authenticate", ~s(Bearer realm="sats_ledger"))
        |> put_status(:unauthorized)
        |> json(%{errors: %{detail: "unauthorized"}})
        |> halt()
    end
  end
end
