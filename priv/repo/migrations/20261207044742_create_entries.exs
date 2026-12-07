defmodule SatsLedger.Repo.Migrations.CreateEntries do
  use Ecto.Migration

  def change do
    create table(:entries) do
      add :account_id, references(:accounts, on_delete: :restrict), null: false
      add :transfer_id, references(:transfers, on_delete: :restrict), null: false
      # Negative for the sending account, positive for the receiving one.
      add :amount, :bigint, null: false

      # Rows here are never updated, only inserted, so there is no updated_at.
      timestamps(type: :utc_datetime, updated_at: false)
    end

    create constraint(:entries, :amount_must_be_nonzero, check: "amount <> 0")
    # Every balance query sums one account's entries, so it needs this index.
    create index(:entries, [:account_id])
    create index(:entries, [:transfer_id])
  end
end
