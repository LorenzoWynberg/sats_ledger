defmodule SatsLedger.Ledger.Transfer do
  @moduledoc """
  A movement of `amount` sats from one account to another. Each transfer is
  backed by exactly two entries: `-amount` on the sender, `+amount` on the
  receiver.

  `idempotency_key` is unique, so a client retrying the same request can
  never create a second transfer.
  """
  use Ecto.Schema
  import Ecto.Changeset

  alias SatsLedger.Ledger.Account

  # Ids and amounts are Postgres bigints (int8); an integer outside that range
  # cannot even be sent in a query, so it must be rejected before it gets there.
  @max_id 9_223_372_036_854_775_807

  # The most sats one transfer may move: 21 million BTC, the whole supply.
  # Capping below the bigint max keeps `SUM(entries.amount)` from overflowing
  # bigint, which would make every later balance read fail.
  @max_amount 2_100_000_000_000_000

  @type t :: %__MODULE__{}

  @doc "The largest id Postgres can store (int8); `Ledger` shares it."
  @spec max_id() :: pos_integer()
  def max_id, do: @max_id

  schema "transfers" do
    field :amount, :integer
    field :idempotency_key, :string

    # Not stored: true when `Ledger.transfer/3` returned a transfer that already
    # existed under the same idempotency key, so the API can answer 200, not 201.
    field :replayed, :boolean, virtual: true, default: false

    belongs_to :from_account, Account
    belongs_to :to_account, Account
    # Set when an agent key sent the payment; its daily limit counts these.
    belongs_to :api_key, SatsLedger.Auth.ApiKey

    timestamps(type: :utc_datetime, updated_at: false)
  end

  @doc """
  Changeset for a new transfer. The idempotency key comes from a request
  header rather than the body, so it is set on the struct, never cast.
  """
  def changeset(transfer, attrs) do
    transfer
    |> cast(attrs, [:from_account_id, :to_account_id, :amount])
    |> validate_required([:from_account_id, :to_account_id, :amount, :idempotency_key])
    |> validate_number(:amount, greater_than: 0, less_than_or_equal_to: @max_amount)
    |> validate_id_range(:from_account_id)
    |> validate_id_range(:to_account_id)
    |> validate_length(:idempotency_key, max: 255)
    |> check_constraint(:amount, name: :amount_must_be_positive)
    |> unique_constraint(:idempotency_key)
    |> foreign_key_constraint(:from_account_id)
    |> foreign_key_constraint(:to_account_id)
  end

  # Any id inside int8's range is allowed, even one no account has (0, -1):
  # the ledger answers those with :not_found. Only an id Postgres cannot take
  # is rejected here, on both ends of the range.
  defp validate_id_range(changeset, field) do
    validate_number(changeset, field,
      greater_than_or_equal_to: -@max_id - 1,
      less_than_or_equal_to: @max_id
    )
  end
end
