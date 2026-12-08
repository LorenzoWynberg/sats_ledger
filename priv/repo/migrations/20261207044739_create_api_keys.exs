defmodule SatsLedger.Repo.Migrations.CreateApiKeys do
  use Ecto.Migration

  # Two kinds of key share this table:
  #   admin keys: no account, no limit
  #   agent keys: one account, and the daily limit its owner signed
  def change do
    create table(:api_keys) do
      add :name, :string, null: false
      add :account_id, references(:accounts, on_delete: :restrict)
      # Only a SHA-256 hash of the key is stored, never the key itself.
      add :token_hash, :binary, null: false
      # The most sats an agent key may send per UTC day, and the account
      # owner's signature over that grant.
      add :daily_limit, :bigint
      add :grant_signature, :binary
      add :revoked_at, :utc_datetime

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create unique_index(:api_keys, [:token_hash])
    create index(:api_keys, [:account_id])

    # An agent key always has its limit and its signed grant; an admin key never does.
    create constraint(:api_keys, :agent_keys_are_granted,
             check: """
             (account_id IS NULL AND daily_limit IS NULL AND grant_signature IS NULL)
             OR (account_id IS NOT NULL AND daily_limit > 0 AND grant_signature IS NOT NULL)
             """
           )
  end
end
