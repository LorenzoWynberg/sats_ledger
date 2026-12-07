defmodule SatsLedger.LedgerFixtures do
  @moduledoc """
  Test helpers for creating accounts and funding them through `SatsLedger.Ledger`.
  """

  alias SatsLedger.Ledger
  alias SatsLedger.Ledger.Account
  alias SatsLedger.Repo

  def account_fixture(attrs \\ %{}) do
    {:ok, account} =
      attrs
      |> Enum.into(%{name: "user #{System.unique_integer([:positive])}"})
      |> Ledger.create_account()

    account
  end

  # Inserted directly: the public API refuses to create external accounts.
  def external_account_fixture do
    Repo.insert!(%Account{name: "external", kind: "external"})
  end

  @doc "Moves `amount` sats from `external` into `account`, the way a deposit is made."
  def fund(%Account{} = external, %Account{} = account, amount) do
    {:ok, transfer} =
      Ledger.transfer(
        %{from_id: external.id, to_id: account.id, amount: amount},
        unique_key()
      )

    transfer
  end

  def unique_key, do: "key-#{System.unique_integer([:positive])}"
end
