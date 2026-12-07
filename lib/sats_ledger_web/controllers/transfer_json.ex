defmodule SatsLedgerWeb.TransferJSON do
  alias SatsLedger.Ledger.Transfer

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

  def errors(%{changeset: changeset}) do
    %{errors: Ecto.Changeset.traverse_errors(changeset, &translate_error/1)}
  end

  defp translate_error({msg, opts}) do
    Enum.reduce(opts, msg, fn {key, value}, acc ->
      String.replace(acc, "%{#{key}}", fn _ -> to_string(value) end)
    end)
  end
end
