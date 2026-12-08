defmodule SatsLedger.Repo.Migrations.CreateAccounts do
  use Ecto.Migration

  # There is deliberately no balance column: a balance is always computed as
  # the sum of the account's entries (see SatsLedger.Ledger.balance/1).
  def change do
    create table(:accounts) do
      add :name, :string, null: false
      add :kind, :string, null: false, default: "user"
      # How friends find the account, such as "lorenzo#4821". Every user
      # account has one; the external account has none.
      add :tag, :string
      # An admin opens the admin tab in their own wallet: creates accounts,
      # makes setup links and signs deposits. Granted with `mix sats.admin`.
      add :admin, :boolean, null: false, default: false
      # The account's Ed25519 public key, registered by the person's wallet.
      # Payments from the account must be signed by the matching private key,
      # which never leaves their device. NULL until the account is set up.
      add :public_key, :binary
      # SHA-256 of the one-time setup code, until the account is set up.
      add :setup_code_hash, :binary

      timestamps(type: :utc_datetime)
    end

    create constraint(:accounts, :kind_must_be_known, check: "kind IN ('user', 'external')")
    create unique_index(:accounts, [:tag])
    create unique_index(:accounts, [:public_key])
    create unique_index(:accounts, [:setup_code_hash])
  end
end
