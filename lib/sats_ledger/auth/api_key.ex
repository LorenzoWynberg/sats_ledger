defmodule SatsLedger.Auth.ApiKey do
  @moduledoc """
  A key that lets a client use the API.

  A key with no `account_id` is an admin key: it may do anything. A key with
  an `account_id` acts for that one account: it sees that account's balance
  and history, and may only send sats from it.
  """
  use Ecto.Schema

  alias SatsLedger.Ledger.Account

  @type t :: %__MODULE__{}

  schema "api_keys" do
    field :name, :string
    field :token_hash, :binary, redact: true
    field :revoked_at, :utc_datetime

    belongs_to :account, Account

    timestamps(type: :utc_datetime, updated_at: false)
  end
end
