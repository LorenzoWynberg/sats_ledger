defmodule SatsLedgerWeb.AccountJSON do
  alias SatsLedger.Ledger.Account

  @doc """
  An account with its balance in integer sats. The balance is passed in
  separately because it is computed from the entries, never stored on the row.
  """
  def show(%{account: %Account{} = account, balance: balance}) do
    %{id: account.id, name: account.name, kind: account.kind, balance: balance}
  end
end
