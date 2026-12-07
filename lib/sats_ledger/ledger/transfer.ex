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

  # Columns are Postgres bigints; a larger integer would fail in the database.
  @max_bigint 9_223_372_036_854_775_807

  @type t :: %__MODULE__{}

  schema "transfers" do
    field :amount, :integer
    field :idempotency_key, :string

    # Not stored: true when `Ledger.transfer/2` returned a transfer that already
    # existed under the same idempotency key, so the API can answer 200, not 201.
    field :replayed, :boolean, virtual: true, default: false

    belongs_to :from_account, Account
    belongs_to :to_account, Account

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
    |> validate_number(:amount, greater_than: 0, less_than_or_equal_to: @max_bigint)
    |> validate_number(:from_account_id, less_than_or_equal_to: @max_bigint)
    |> validate_number(:to_account_id, less_than_or_equal_to: @max_bigint)
    |> validate_length(:idempotency_key, max: 255)
    |> check_constraint(:amount, name: :amount_must_be_positive)
    |> unique_constraint(:idempotency_key)
    |> foreign_key_constraint(:from_account_id)
    |> foreign_key_constraint(:to_account_id)
  end
end
