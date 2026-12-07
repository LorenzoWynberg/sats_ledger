defmodule SatsLedger.Repo.Migrations.AddSigningKeys do
  use Ecto.Migration

  def change do
    alter table(:accounts) do
      # The account's Ed25519 public key, registered by the person's wallet.
      # Payments from the account must be signed by the matching private key,
      # which never leaves their device. NULL until the account is set up.
      add :public_key, :binary
      # SHA-256 of the one-time setup code, until the account is set up.
      add :setup_code_hash, :binary
    end

    create unique_index(:accounts, [:public_key])
    create unique_index(:accounts, [:setup_code_hash])

    alter table(:api_keys) do
      # Agent keys: the most sats the key may send per UTC day, and the
      # account owner's signature over that grant.
      add :daily_limit, :bigint
      add :grant_signature, :binary
    end

    alter table(:transfers) do
      # The agent key that sent this payment, if an agent sent it.
      add :api_key_id, references(:api_keys, on_delete: :restrict)
    end

    create index(:transfers, [:api_key_id, :inserted_at])

    # Account keys issued before this change carry no grant from the account
    # owner. They stop working; owners create agent keys from their wallet.
    execute "UPDATE api_keys SET revoked_at = now() WHERE account_id IS NOT NULL AND revoked_at IS NULL",
            ""
  end
end
