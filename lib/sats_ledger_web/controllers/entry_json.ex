defmodule SatsLedgerWeb.EntryJSON do
  alias SatsLedger.Ledger.Entry

  def index(%{entries: entries}), do: %{data: Enum.map(entries, &data/1)}

  defp data(%Entry{} = entry) do
    %{
      id: entry.id,
      transfer_id: entry.transfer_id,
      amount: entry.amount,
      inserted_at: entry.inserted_at
    }
  end
end
