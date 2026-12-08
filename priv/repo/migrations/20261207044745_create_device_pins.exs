defmodule SatsLedger.Repo.Migrations.CreateDevicePins do
  use Ecto.Migration

  def change do
    # A device unlocked with a PIN. The browser keeps the 12 words sealed
    # with a key made from the PIN and `secret`; the server hands `secret`
    # out only for the right PIN, and deletes it after too many wrong ones.
    create table(:device_pins) do
      add :account_id, references(:accounts, on_delete: :delete_all), null: false
      add :device_id, :string, null: false
      add :pin_hash, :string, null: false
      add :secret, :binary, null: false
      add :failed_attempts, :integer, null: false, default: 0

      timestamps(type: :utc_datetime)
    end

    create unique_index(:device_pins, [:account_id, :device_id])
  end
end
