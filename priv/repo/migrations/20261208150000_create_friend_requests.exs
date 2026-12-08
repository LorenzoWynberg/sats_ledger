defmodule SatsLedger.Repo.Migrations.CreateFriendRequests do
  use Ecto.Migration

  # A request to become friends, waiting for the other person to accept.
  # One row per (from, to) pair: asking twice is still one request.
  def change do
    create table(:friend_requests, primary_key: false) do
      add :from_id, references(:accounts, on_delete: :delete_all), primary_key: true
      add :to_id, references(:accounts, on_delete: :delete_all), primary_key: true

      timestamps(type: :utc_datetime, updated_at: false)
    end

    # "My incoming requests" looks up by to_id.
    create index(:friend_requests, [:to_id])
    create constraint(:friend_requests, :not_to_self, check: "from_id <> to_id")
  end
end
