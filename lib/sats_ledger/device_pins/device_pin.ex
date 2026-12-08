defmodule SatsLedger.DevicePins.DevicePin do
  @moduledoc """
  One device unlocked with a PIN. See `SatsLedger.DevicePins`.
  """
  use Ecto.Schema

  @type t :: %__MODULE__{}

  schema "device_pins" do
    field :account_id, :id
    field :device_id, :string
    field :pin_hash, :string, redact: true
    field :secret, :binary, redact: true
    field :failed_attempts, :integer, default: 0

    timestamps(type: :utc_datetime)
  end
end
