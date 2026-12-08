defmodule SatsLedgerWeb.AccountJSON do
  alias SatsLedger.Ledger.Account

  @doc """
  Every account under a `data` key, like the entries list. An account whose
  balance the caller may not see comes without a `balance` key.
  """
  def index(%{accounts: accounts}) do
    %{data: for({account, balance} <- accounts, do: listed(account, balance))}
  end

  defp listed(account, nil), do: Map.delete(show(%{account: account, balance: nil}), :balance)
  defp listed(account, balance), do: show(%{account: account, balance: balance})

  @doc """
  An account with its balance in integer sats. The balance is passed in
  separately because it is computed from the entries, never stored on the row.
  """
  def show(%{account: %Account{} = account, balance: balance}) do
    %{
      id: account.id,
      name: account.name,
      tag: account.tag,
      kind: account.kind,
      balance: balance,
      set_up: account.public_key != nil
    }
  end
end
