defmodule SatsLedgerWeb.AccountJSON do
  alias SatsLedger.Ledger.Account

  @doc """
  An account with its balance in integer sats. The balance is passed in
  separately because it is computed from the entries, never stored on the row.
  """
  def show(%{account: %Account{} = account, balance: balance}) do
    %{id: account.id, name: account.name, kind: account.kind, balance: balance}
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
