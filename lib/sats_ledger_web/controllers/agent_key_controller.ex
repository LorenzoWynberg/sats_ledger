defmodule SatsLedgerWeb.AgentKeyController do
  @moduledoc """
  A signed-in person managing the keys their agents use. Only a wallet
  session may do this: an agent cannot make more agents, and an admin cannot
  make one for anybody, since each grant carries the owner's signature.
  """
  use SatsLedgerWeb, :controller

  alias SatsLedger.{Auth, Signing}

  action_fallback SatsLedgerWeb.FallbackController

  def index(conn, _params) do
    with {:ok, account_id} <- session(conn) do
      json(conn, %{data: Enum.map(Auth.list_agent_keys(account_id), &render_key/1)})
    end
  end

  # The token is in this response and nowhere else: only its hash is stored.
  def create(conn, params) do
    with {:ok, account_id} <- session(conn),
         {:ok, sig} <- decode(params["signature"]),
         grant = %{
           name: params["name"],
           daily_limit: params["daily_limit"],
           # Optional: absent (nil) means the agent may not pay over Lightning.
           lightning_daily_limit: params["lightning_daily_limit"],
           nonce: params["nonce"],
           signature: sig
         },
         {:ok, token, key} <- Auth.create_agent_key(account_id, grant) do
      conn |> put_status(:created) |> json(Map.put(render_key(key), :token, token))
    end
  end

  def delete(conn, %{"id" => id}) do
    with {:ok, account_id} <- session(conn),
         :ok <- Auth.revoke_agent_key(account_id, id) do
      send_resp(conn, :no_content, "")
    end
  end

  defp session(%{assigns: %{principal: {:session, account_id}}}), do: {:ok, account_id}
  defp session(_conn), do: {:error, :forbidden}

  defp decode(value) do
    case Signing.decode(value) do
      {:ok, sig} -> {:ok, sig}
      :error -> {:error, :invalid_signature}
    end
  end

  defp render_key(key) do
    %{
      id: key.id,
      name: key.name,
      daily_limit: key.daily_limit,
      lightning_daily_limit: key.lightning_daily_limit,
      inserted_at: key.inserted_at
    }
  end
end
