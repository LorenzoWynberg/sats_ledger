defmodule SatsLedgerWeb.TransferController do
  use SatsLedgerWeb, :controller

  alias SatsLedger.Ledger

  # Any `{:error, _}` an action returns is rendered by the FallbackController.
  action_fallback SatsLedgerWeb.FallbackController

  # Every transfer, or with `account_id` only those into or out of that
  # account (an unknown account is a 404, as for entries).
  def index(conn, params) do
    with {:ok, opts} <- account_filter(params["account_id"]) do
      transfers =
        Ledger.list_transfers([limit: SatsLedgerWeb.Limit.parse(params["limit"])] ++ opts)

      render(conn, :index, transfers: transfers)
    end
  end

  defp account_filter(nil), do: {:ok, []}

  defp account_filter(id) do
    with {:ok, account} <- Ledger.get_account(id), do: {:ok, [account_id: account.id]}
  end

  def create(conn, params) do
    attrs = %{from_id: params["from_id"], to_id: params["to_id"], amount: params["amount"]}

    with {:ok, key} <- idempotency_key(conn),
         {:ok, transfer} <- Ledger.transfer(attrs, key) do
      # 201 for a new transfer; 200 when the key was already used for this
      # same request (same sender, receiver and amount) and the stored
      # transfer is returned unchanged. A different request under a used key
      # never gets here: Ledger.transfer/2 returns :idempotency_conflict,
      # which the FallbackController renders as 422.
      conn
      |> put_status(if transfer.replayed, do: :ok, else: :created)
      |> render(:show, transfer: transfer)
    end
  end

  defp idempotency_key(conn) do
    case get_req_header(conn, "idempotency-key") do
      # A header can carry any bytes. Postgres rejects a string that is not
      # valid UTF-8 and the request would crash with a 500, so refuse it here.
      [key | _] when key != "" ->
        if String.valid?(key), do: {:ok, key}, else: {:error, :invalid_idempotency_key}

      _ ->
        {:error, :missing_idempotency_key}
    end
  end
end
