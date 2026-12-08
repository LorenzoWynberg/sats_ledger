defmodule SatsLedger.Repo.Migrations.CreateFriendships do
  use Ecto.Migration

  # Who may see and pay whom. A friendship is stored once in each direction,
  # so "my friends" is one indexed lookup on account_id.
  def change do
    create table(:friendships, primary_key: false) do
      add :account_id, references(:accounts, on_delete: :delete_all),
        null: false,
        primary_key: true

      add :friend_id, references(:accounts, on_delete: :delete_all),
        null: false,
        primary_key: true

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create index(:friendships, [:friend_id])

    create constraint(:friendships, :not_own_friend, check: "account_id <> friend_id")
  end
end
