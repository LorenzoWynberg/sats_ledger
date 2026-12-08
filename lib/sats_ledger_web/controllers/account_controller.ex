defmodule SatsLedgerWeb.AccountController do
  use SatsLedgerWeb, :controller

  alias SatsLedger.{Auth, Friends, Ledger}

  # Any `{:error, _}` an action returns is rendered by the FallbackController.
  action_fallback SatsLedgerWeb.FallbackController

  # An admin sees every account. A person, or their agent, sees themselves and
  # their friends (the people they can pay), and only their own balance.
  #
  # `?scope=all` is for an admin's wallet: every account, every balance.
  def index(conn, %{"scope" => "all"}) do
    with :ok <- Auth.authorize_admin(conn.assigns.principal) do
      render(conn, :index, accounts: Ledger.list_accounts())
    end
  end

  def index(conn, _params) do
    principal = conn.assigns.principal

    visible =
      case Auth.account_id(principal) do
        nil -> :all
        id -> [id | Friends.friend_ids(id)]
      end

    accounts =
      for {account, balance} <- Ledger.list_accounts(visible) do
        {account, if(Auth.authorize_read(principal, account.id) == :ok, do: balance)}
      end

    render(conn, :index, accounts: accounts)
  end

  def show(conn, %{"id" => id}) do
    with :ok <- Auth.authorize_read(conn.assigns.principal, id),
         {:ok, account} <- Ledger.get_account(id) do
      render(conn, :show, account: account, balance: Ledger.balance(account.id))
    end
  end

  # A one-time link for a person who forgot their password (no email is
  # sent: the admin hands it over). It changes only the password; their sats
  # still need their 12 words or passkey.
  def reset_code(conn, %{"account_id" => id}) do
    with :ok <- Auth.authorize_admin(conn.assigns.principal),
         {:ok, code} <- Auth.new_reset_code(id) do
      conn |> put_status(:created) |> json(%{reset_url: SatsLedgerWeb.Session.reset_url(code)})
    end
  end
end
