defmodule SatsLedgerWeb.TransferController do
  use SatsLedgerWeb, :controller

  alias SatsLedger.Ledger

  # Any `{:error, _}` an action returns is rendered by the FallbackController.
  action_fallback SatsLedgerWeb.FallbackController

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
      [key | _] when key != "" -> {:ok, key}
      _ -> {:error, :missing_idempotency_key}
    end
  end
end
