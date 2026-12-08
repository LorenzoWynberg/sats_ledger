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
    # How friends find the account, e.g. "lorenzo#4821". Made once, from the
    # name, when the account is created; it never changes, so a tag someone
    # was given keeps pointing at the same person after a rename.
    field :tag, :string
    # Never cast from input: granted only with `mix sats.admin`.
    field :admin, :boolean, default: false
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
    |> put_tag()
    |> unique_constraint(:tag)
  end

  @doc "Changeset for the owner renaming their account. The tag stays."
  def rename_changeset(account, attrs) do
    account
    |> cast(attrs, [:name])
    |> validate_required([:name])
    |> validate_length(:name, max: 255)
  end

  # The name boiled down to lowercase letters and digits, plus 4 random
  # digits so two people called Ana get different tags.
  defp put_tag(changeset) do
    base =
      (get_field(changeset, :name) || "")
      |> String.downcase()
      |> String.replace(~r/[^a-z0-9]/, "")
      |> String.slice(0, 16)

    base = if base == "", do: "user", else: base
    put_change(changeset, :tag, "#{base}##{Enum.random(1000..9999)}")
  end
end
