defmodule SatsLedgerWeb.AccountController do
  use SatsLedgerWeb, :controller

  alias SatsLedger.Ledger

  # Error responses are handled inline for now; #5 moves them into one
  # FallbackController shared by every API controller.

  def create(conn, params) do
    case Ledger.create_account(params) do
      {:ok, account} ->
        conn
        |> put_status(:created)
        |> render(:show, account: account, balance: 0)

      {:error, changeset} ->
        conn
        |> put_status(:unprocessable_entity)
        |> render(:errors, changeset: changeset)
    end
  end

  def show(conn, %{"id" => id}) do
    case Ledger.get_account(id) do
      {:ok, account} ->
        render(conn, :show, account: account, balance: Ledger.balance(account.id))

      {:error, :not_found} ->
        conn
        |> put_status(:not_found)
        |> json(%{errors: %{detail: "not_found"}})
    end
  end
end
