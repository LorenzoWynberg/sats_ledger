defmodule SatsLedgerWeb.AccountController do
  use SatsLedgerWeb, :controller

  alias SatsLedger.{Auth, Ledger}

  # Any `{:error, _}` an action returns is rendered by the FallbackController.
  action_fallback SatsLedgerWeb.FallbackController

  # Everyone with a key sees the directory (ids and names), so an account key
  # can find who to pay; balances are shown only where the key may see them.
  def index(conn, _params) do
    key = conn.assigns.api_key

    accounts =
      for {account, balance} <- Ledger.list_accounts() do
        visible = Auth.authorize_account(key, account.id) == :ok
        {account, if(visible, do: balance)}
      end

    render(conn, :index, accounts: accounts)
  end

  # Creating accounts is for admins only.
  def create(conn, params) do
    with :ok <- Auth.authorize_admin(conn.assigns.api_key),
         {:ok, account} <- Ledger.create_account(params) do
      conn
      |> put_status(:created)
      |> render(:show, account: account, balance: 0)
    end
  end

  def show(conn, %{"id" => id}) do
    with :ok <- Auth.authorize_account(conn.assigns.api_key, id),
         {:ok, account} <- Ledger.get_account(id) do
      render(conn, :show, account: account, balance: Ledger.balance(account.id))
    end
  end
end
