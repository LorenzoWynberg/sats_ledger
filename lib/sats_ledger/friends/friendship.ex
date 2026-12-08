defmodule SatsLedger.Friends.Friendship do
  @moduledoc """
  One direction of a friendship: `account_id` may see and pay `friend_id`.
  `SatsLedger.Friends` always writes both directions together.
  """
  use Ecto.Schema

  @type t :: %__MODULE__{}

  @primary_key false
  schema "friendships" do
    field :account_id, :id, primary_key: true
    field :friend_id, :id, primary_key: true

    timestamps(type: :utc_datetime, updated_at: false)
  end
end
