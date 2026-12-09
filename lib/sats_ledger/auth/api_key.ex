defmodule SatsLedger.Auth.ApiKey do
  @moduledoc """
  A key that lets a client use the API.

  A key with no `account_id` is an admin key: it creates accounts, makes
  deposits and sees everything, but cannot send from anyone's account.

  A key with an `account_id` is an agent key, made by that account's owner in
  their wallet: it sees that account and may send from it, at most
  `daily_limit` sats per UTC day. `grant_signature` is the owner's signature
  over that grant (see `SatsLedger.Signing.grant_message/5`).

  An agent key may also pay over Lightning, at most `lightning_daily_limit`
  sats per UTC day, counted apart from `daily_limit`. `nil` means it may not
  pay over Lightning at all. The owner signs that limit in the same grant.
  """
  use Ecto.Schema

  alias SatsLedger.Ledger.Account

  @type t :: %__MODULE__{}

  schema "api_keys" do
    field :name, :string
    field :token_hash, :binary, redact: true
    field :revoked_at, :utc_datetime
    field :daily_limit, :integer
    field :lightning_daily_limit, :integer
    field :grant_signature, :binary

    belongs_to :account, Account

    timestamps(type: :utc_datetime, updated_at: false)
  end
end
