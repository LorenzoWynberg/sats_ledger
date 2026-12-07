defmodule SatsLedger.Repo.Migrations.CreateTransfers do
  use Ecto.Migration

  def change do
    create table(:transfers) do
      add :from_account_id, references(:accounts, on_delete: :restrict), null: false
      add :to_account_id, references(:accounts, on_delete: :restrict), null: false
      # Amounts are integer sats; :bigint because a sat count passes 2^31 quickly.
      add :amount, :bigint, null: false
      add :idempotency_key, :string, null: false

      # Rows here are never updated, only inserted, so there is no updated_at.
      timestamps(type: :utc_datetime, updated_at: false)
    end

    create constraint(:transfers, :amount_must_be_positive, check: "amount > 0")
    # The unique index is what makes a retried Idempotency-Key unable to pay twice.
    create unique_index(:transfers, [:idempotency_key])
    create index(:transfers, [:from_account_id])
    create index(:transfers, [:to_account_id])
  end
end
