defmodule SatsLedger.Repo.Migrations.CreateLightningPayments do
  use Ecto.Migration

  # One row per invoice an agent pays over Lightning. The ledger records the
  # money (a debit transfer, maybe a refund); this row records the Lightning
  # side: which invoice, its status, and what the node reported.
  def change do
    create table(:lightning_payments) do
      add :api_key_id, references(:api_keys, on_delete: :restrict), null: false
      # The agent's own key for this call: a retry with it never pays again.
      add :idempotency_key, :string, null: false
      add :url, :text, null: false
      # The L402 token half the seller handed out with the invoice.
      add :macaroon, :text, null: false
      add :payment_request, :text, null: false
      add :payment_hash, :string, null: false
      add :amount_sat, :bigint, null: false
      add :fee_budget_sat, :bigint, null: false
      # What the node actually paid in routing fees, exact (millisats) and as
      # the ledger records it (rounded up to whole sats). Set on success.
      add :fee_msat, :bigint
      add :fee_sat, :bigint
      add :preimage, :string
      add :status, :string, null: false
      add :failure_reason, :text
      add :debit_transfer_id, references(:transfers, on_delete: :restrict)
      add :refund_transfer_id, references(:transfers, on_delete: :restrict)

      timestamps(type: :utc_datetime)
    end

    create constraint(:lightning_payments, :status_must_be_known,
             check: "status IN ('reserving', 'pending', 'succeeded', 'failed')"
           )

    create constraint(:lightning_payments, :amounts_must_be_positive,
             check: "amount_sat > 0 AND fee_budget_sat > 0"
           )

    # Created before the payment_hash index on purpose: Postgres checks unique
    # indexes in creation order, so a retry (same agent key, same idempotency
    # key) is reported as that, not as a reused payment hash.
    create unique_index(:lightning_payments, [:api_key_id, :idempotency_key])
    # The second line of defence against paying one invoice twice (LND
    # refusing a repeat payment is the first).
    create unique_index(:lightning_payments, [:payment_hash])
    # The reconciler looks for rows still `reserving` or `pending`.
    create index(:lightning_payments, [:status])
  end
end
