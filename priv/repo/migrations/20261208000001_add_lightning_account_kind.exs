defmodule SatsLedger.Repo.Migrations.AddLightningAccountKind do
  use Ecto.Migration

  # The `lightning` account stands for sats that left the ledger through our
  # Lightning node. An agent paying an invoice moves sats to it; a refund (an
  # unused fee budget, a failed payment) moves them back.
  def change do
    # A check constraint cannot be altered in place: drop it and create the
    # wider one. Both steps are given so `mix ecto.rollback` can undo them.
    drop constraint(:accounts, :kind_must_be_known, check: "kind IN ('user', 'external')")

    create constraint(:accounts, :kind_must_be_known,
             check: "kind IN ('user', 'external', 'lightning')"
           )

    # There is exactly one lightning account (Ledger.lightning_account!/0
    # looks it up by kind). A partial unique index allows any number of user
    # accounts but at most one row whose kind is 'lightning'.
    create unique_index(:accounts, [:kind],
             where: "kind = 'lightning'",
             name: :accounts_one_lightning_account
           )

    # The most sats an agent key may pay over Lightning per UTC day, signed by
    # the owner like `daily_limit`. NULL means the key may not use Lightning.
    alter table(:api_keys) do
      add :lightning_daily_limit, :bigint
    end

    # Only an agent key can hold a Lightning grant, and a grant is positive.
    create constraint(:api_keys, :lightning_limit_is_positive,
             check:
               "lightning_daily_limit IS NULL OR (account_id IS NOT NULL AND lightning_daily_limit > 0)"
           )
  end
end
