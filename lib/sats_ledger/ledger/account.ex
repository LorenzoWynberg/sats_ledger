defmodule SatsLedger.Ledger.Account do
  @moduledoc """
  An account that holds sats. It stores no balance: the balance is the sum of
  its entries, so it can never drift from the ledger.

  `kind` is `"user"` (may never go below 0) or `"external"` (the outside world;
  money enters the ledger as a transfer from it, so it goes negative).
  """
  use Ecto.Schema
  import Ecto.Changeset

  @type t :: %__MODULE__{}

  @kinds ~w(user external)

  schema "accounts" do
    field :name, :string
    field :kind, :string, default: "user"
    # See SatsLedger.Signing. NULL until the person sets up their wallet.
    field :public_key, :binary
    field :setup_code_hash, :binary, redact: true

    timestamps(type: :utc_datetime)
  end

  @doc """
  Changeset for creating an account from outside input.

  Only `name` is cast. `kind` is never taken from input: an `"external"`
  account may go negative, so letting a client create one would let it mint
  sats. Code that needs one sets `kind` on the struct (see `priv/repo/seeds.exs`).
  """
  def changeset(account, attrs) do
    account
    |> cast(attrs, [:name])
    |> validate_required([:name])
    |> validate_length(:name, max: 255)
    # `kind` is never cast, so these two guard a `kind` set in code on the struct.
    |> validate_inclusion(:kind, @kinds)
    |> check_constraint(:kind, name: :kind_must_be_known)
  end
end
