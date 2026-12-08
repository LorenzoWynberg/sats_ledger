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
      # Signing in: an email (stored lowercase) and a salted, slow hash of the
      # password. The external account has neither.
      add :email, :string
      add :password_hash, :string
      # SHA-256 of a one-time password reset code an admin made, until used.
      add :reset_code_hash, :binary
      # An admin opens the admin tab in their own wallet: sees everyone, signs
      # deposits, makes reset links. Granted with `mix sats.admin`.
      add :admin, :boolean, null: false, default: false
      # The account's Ed25519 public key, made from the person's 12 words in
      # their browser after their first sign-in. Payments from the account
      # must be signed by the matching private key, which never leaves their
      # device. NULL until they make their words.
      add :public_key, :binary
      # Ask for the PIN or passkey before each payment from the wallet.
      add :confirm_payments, :boolean, null: false, default: false

      timestamps(type: :utc_datetime)
    end

    create constraint(:accounts, :kind_must_be_known, check: "kind IN ('user', 'external')")
    create unique_index(:accounts, [:tag])
    create unique_index(:accounts, [:public_key])
    create unique_index(:accounts, [:email])
    create unique_index(:accounts, [:reset_code_hash])
  end
end
