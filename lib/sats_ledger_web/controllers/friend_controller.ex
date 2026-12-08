defmodule SatsLedgerWeb.FriendController do
  @moduledoc """
  A person's own corner: their profile (name and tag), and their friends.
  A wallet session or an agent key may use these; an admin key acts for no
  account, so it is refused.
  """
  use SatsLedgerWeb, :controller

  alias SatsLedger.{Auth, Friends, Ledger}
  alias SatsLedgerWeb.AccountJSON

  action_fallback SatsLedgerWeb.FallbackController

  # `admin` tells the wallet whether to show its admin tab. It may only do
  # anything with it from a wallet session: an agent is never an admin.
  def me(conn, _params) do
    with {:ok, id} <- own_account(conn),
         {:ok, account} <- Ledger.get_account(id) do
      admin? = Auth.authorize_admin(conn.assigns.principal) == :ok

      json(
        conn,
        Map.put(
          AccountJSON.show(%{account: account, balance: Ledger.balance(id)}),
          :admin,
          admin?
        )
      )
    end
  end

  def rename(conn, params) do
    with {:ok, id} <- own_account(conn),
         {:ok, account} <- Ledger.rename_account(id, Map.take(params, ["name"])) do
      json(conn, AccountJSON.show(%{account: account, balance: Ledger.balance(id)}))
    end
  end

  # Body: {"tag": "ana#4821"}. Replies with the new friend (no balance).
  def add(conn, params) do
    with {:ok, id} <- own_account(conn),
         {:ok, friend} <- Friends.add_by_tag(id, params["tag"]) do
      conn
      |> put_status(:created)
      |> json(Map.delete(AccountJSON.show(%{account: friend, balance: nil}), :balance))
    end
  end

  # Body: {"name": "Ana"}. Makes Ana's account as a friend and replies with
  # the link she opens to set up her wallet. The code is in this response
  # only; the server keeps just its hash.
  def invite(conn, params) do
    with {:ok, id} <- own_account(conn),
         {:ok, account, code} <- Friends.invite(id, Map.take(params, ["name"])) do
      account_json = Map.delete(AccountJSON.show(%{account: account, balance: nil}), :balance)

      conn
      |> put_status(:created)
      |> json(%{account: account_json, setup_code: code, setup_url: setup_url(code)})
    end
  end

  @doc "The link a new person opens to set up their wallet."
  def setup_url(code), do: SatsLedgerWeb.Endpoint.url() <> "/#setup=" <> code

  defp own_account(conn) do
    case Auth.account_id(conn.assigns.principal) do
      nil -> {:error, :forbidden}
      id -> {:ok, id}
    end
  end
end
