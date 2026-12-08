defmodule SatsLedgerWeb.TransferJSON do
  alias SatsLedger.Ledger.Transfer

  def index(%{transfers: transfers}) do
    %{data: Enum.map(transfers, &show(%{transfer: &1}))}
  end

  def show(%{transfer: %Transfer{} = transfer}) do
    %{
      id: transfer.id,
      from_id: transfer.from_account_id,
      to_id: transfer.to_account_id,
      amount: transfer.amount,
      idempotency_key: transfer.idempotency_key,
      inserted_at: transfer.inserted_at
    }
  end
end
