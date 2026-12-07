defmodule SatsLedger.Repo.Migrations.CreateAccounts do
  use Ecto.Migration

  # There is deliberately no balance column: a balance is always computed as
  # the sum of the account's entries (see SatsLedger.Ledger.balance/1).
  def change do
    create table(:accounts) do
      add :name, :string, null: false
      add :kind, :string, null: false, default: "user"

      timestamps(type: :utc_datetime)
    end

    create constraint(:accounts, :kind_must_be_known, check: "kind IN ('user', 'external')")
  end
end
