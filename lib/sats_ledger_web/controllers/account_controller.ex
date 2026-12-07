defmodule SatsLedgerWeb.AccountController do
  use SatsLedgerWeb, :controller

  alias SatsLedger.{Auth, Ledger}

  # Any `{:error, _}` an action returns is rendered by the FallbackController.
  action_fallback SatsLedgerWeb.FallbackController

  # Everyone signed in sees the directory (ids and names), so a person or an
  # agent can find who to pay; balances only where the caller may see them.
  def index(conn, _params) do
    principal = conn.assigns.principal

    accounts =
      for {account, balance} <- Ledger.list_accounts() do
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
