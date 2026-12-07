defmodule SatsLedgerWeb.KeyController do
  use SatsLedgerWeb, :controller

  alias SatsLedger.Auth

  action_fallback SatsLedgerWeb.FallbackController

  # Issues an account key (admin only). The token is in this response and
  # nowhere else: only its hash is stored.
  def create(conn, %{"account_id" => account_id} = params) do
    name = params["name"] || "account key"

    with :ok <- Auth.authorize_admin(conn.assigns.api_key),
         {:ok, id} <- cast_id(account_id),
         {:ok, token, key} <- Auth.create_key(name, id) do
      conn
      |> put_status(:created)
      |> json(%{id: key.id, name: key.name, account_id: key.account_id, token: token})
    end
  end

  defp cast_id(id) do
    case Ecto.Type.cast(:id, id) do
      {:ok, id} when is_integer(id) -> {:ok, id}
      _ -> {:error, :not_found}
    end
  end
end
