defmodule SatsLedgerWeb.AccountController do
  use SatsLedgerWeb, :controller

  alias SatsLedger.Ledger

  # Any `{:error, _}` an action returns is rendered by the FallbackController.
  action_fallback SatsLedgerWeb.FallbackController

  def index(conn, _params) do
    render(conn, :index, accounts: Ledger.list_accounts())
  end

  def create(conn, params) do
    with {:ok, account} <- Ledger.create_account(params) do
      conn
      |> put_status(:created)
      |> render(:show, account: account, balance: 0)
    end
  end

  def show(conn, %{"id" => id}) do
    with {:ok, account} <- Ledger.get_account(id) do
      render(conn, :show, account: account, balance: Ledger.balance(account.id))
    end
  end
end
