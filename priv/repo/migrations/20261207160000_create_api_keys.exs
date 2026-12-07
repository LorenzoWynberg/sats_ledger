defmodule SatsLedger.Repo.Migrations.CreateApiKeys do
  use Ecto.Migration

  def change do
    create table(:api_keys) do
      add :name, :string, null: false
      # NULL means an admin key; otherwise the one account the key acts for.
      add :account_id, references(:accounts, on_delete: :restrict)
      # Only a SHA-256 hash of the key is stored, never the key itself.
      add :token_hash, :binary, null: false
      add :revoked_at, :utc_datetime

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create unique_index(:api_keys, [:token_hash])
    create index(:api_keys, [:account_id])
  end
end
