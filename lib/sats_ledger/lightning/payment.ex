defmodule SatsLedger.Lightning.Payment do
  @moduledoc """
  One invoice an agent pays over Lightning.

  Its `status` moves one way:

    * `"reserving"`: the row exists, the ledger debit may not have committed
      yet. Nothing has been paid.
    * `"pending"`: the agent's account has been debited `amount_sat +
      fee_budget_sat` (`debit_transfer_id`). The invoice may now be paid; until
      the node gives a final answer, nobody knows whether the sats arrived.
    * `"succeeded"`: paid. `preimage` is the proof, `fee_sat` the fee the
      ledger kept (`fee_msat` rounded up); any unused budget was refunded.
    * `"failed"`: not paid (`failure_reason` says why); whatever was debited
      was refunded (`refund_transfer_id`).
  """
  use Ecto.Schema
  import Ecto.Changeset

  alias SatsLedger.Auth.ApiKey
  alias SatsLedger.Ledger.Transfer

  @type t :: %__MODULE__{}

  schema "lightning_payments" do
    field :idempotency_key, :string
    field :url, :string
    field :macaroon, :string
    field :payment_request, :string
    field :payment_hash, :string
    field :amount_sat, :integer
    field :fee_budget_sat, :integer
    field :fee_msat, :integer
    field :fee_sat, :integer
    field :preimage, :string
    field :status, :string, default: "reserving"
    field :failure_reason, :string

    belongs_to :api_key, ApiKey
    belongs_to :debit_transfer, Transfer
    belongs_to :refund_transfer, Transfer

    timestamps(type: :utc_datetime)
  end

  @doc """
  Changeset for a new payment. `api_key_id` is set on the struct by the
  caller, never cast (it is whoever is paying, not something they choose).
  """
  def changeset(payment, attrs) do
    payment
    |> cast(attrs, [
      :idempotency_key,
      :url,
      :macaroon,
      :payment_request,
      :payment_hash,
      :amount_sat,
      :fee_budget_sat
    ])
    |> validate_required([
      :idempotency_key,
      :url,
      :macaroon,
      :payment_request,
      :payment_hash,
      :amount_sat,
      :fee_budget_sat
    ])
    |> validate_number(:amount_sat, greater_than: 0)
    |> validate_number(:fee_budget_sat, greater_than: 0)
    # Turn the unique indexes' errors into changeset errors instead of
    # exceptions, so `Lightning.reserve/2` can tell a retry from a reused hash.
    |> unique_constraint([:api_key_id, :idempotency_key])
    |> unique_constraint(:payment_hash)
  end
end
