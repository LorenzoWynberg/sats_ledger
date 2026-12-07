defmodule SatsLedger.Ledger.Entry do
  @moduledoc """
  One line of the ledger: a signed amount of sats on one account, written as
  half of a transfer. Entries are only ever inserted, never updated, and the
  entries of every transfer sum to 0, so the whole table always sums to 0.
  """
  use Ecto.Schema

  alias SatsLedger.Ledger.{Account, Transfer}

  @type t :: %__MODULE__{}

  schema "entries" do
    field :amount, :integer

    belongs_to :account, Account
    belongs_to :transfer, Transfer

    timestamps(type: :utc_datetime, updated_at: false)
  end
end
