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
      public_key = account.public_key && Base.url_encode64(account.public_key, padding: false)

      json(
        conn,
        AccountJSON.show(%{account: account, balance: Ledger.balance(id)})
        |> Map.merge(%{admin: admin?, email: account.email, public_key: public_key})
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

  # A link to send someone who has no account yet. Whoever signs up with it
  # starts as the inviter's friend. Nothing is created, and no email is sent:
  # the person shares the link however they like.
  def invite(conn, _params) do
    with {:ok, id} <- own_account(conn) do
      conn |> put_status(:created) |> json(%{invite_url: SatsLedgerWeb.Session.invite_url(id)})
    end
  end

  defp own_account(conn) do
    case Auth.account_id(conn.assigns.principal) do
      nil -> {:error, :forbidden}
      id -> {:ok, id}
    end
  end
end
