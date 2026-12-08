defmodule SatsLedger.Friends.FriendRequest do
  @moduledoc """
  `from_id` asked to be friends with `to_id`, who has not answered yet.
  Accepting turns it into a friendship; declining or cancelling deletes it.
  """
  use Ecto.Schema

  @type t :: %__MODULE__{}

  @primary_key false
  schema "friend_requests" do
    field :from_id, :id, primary_key: true
    field :to_id, :id, primary_key: true

    timestamps(type: :utc_datetime, updated_at: false)
  end
end
