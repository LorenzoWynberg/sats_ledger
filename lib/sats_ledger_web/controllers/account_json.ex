defmodule SatsLedgerWeb.AccountJSON do
  alias SatsLedger.Ledger.Account

  @doc "Every account with its balance, under a `data` key like the entries list."
  def index(%{accounts: accounts}) do
    %{data: for({account, balance} <- accounts, do: show(%{account: account, balance: balance}))}
  end

  @doc """
  An account with its balance in integer sats. The balance is passed in
  separately because it is computed from the entries, never stored on the row.
  """
  def show(%{account: %Account{} = account, balance: balance}) do
    %{id: account.id, name: account.name, kind: account.kind, balance: balance}
  end
end
