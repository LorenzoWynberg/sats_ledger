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

  # Creating accounts is for admins only. The person then sets up their wallet
  # with a setup code (see setup_code/2).
  def create(conn, params) do
    with :ok <- Auth.authorize_admin(conn.assigns.principal),
         {:ok, account} <- Ledger.create_account(params) do
      conn
      |> put_status(:created)
      |> render(:show, account: account, balance: 0)
    end
  end

  def show(conn, %{"id" => id}) do
    with :ok <- Auth.authorize_read(conn.assigns.principal, id),
         {:ok, account} <- Ledger.get_account(id) do
      render(conn, :show, account: account, balance: Ledger.balance(account.id))
    end
  end

  # A one-time code the admin sends the person so they can set up their
  # wallet. Refused once the account has a key: no one can take it over.
  def setup_code(conn, %{"account_id" => id}) do
    with :ok <- Auth.authorize_admin(conn.assigns.principal),
         {:ok, code} <- Auth.new_setup_code(id) do
      conn |> put_status(:created) |> json(%{setup_code: code})
    end
  end
end
