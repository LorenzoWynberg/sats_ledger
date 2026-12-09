defmodule SatsLedger.Ledger.Account do
  @moduledoc """
  An account that holds sats. It stores no balance: the balance is the sum of
  its entries, so it can never drift from the ledger.

  `kind` is one of:

    * `"user"`: a person's account; may never go below 0.
    * `"external"`: the outside world. Money enters the ledger as a transfer
      from it, so it goes negative.
    * `"lightning"`: sats that left through our Lightning node. An agent's
      Lightning payment is a transfer to it and a refund a transfer back; like
      `external` it stands for the world outside, so it may go negative.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @type t :: %__MODULE__{}

  @kinds ~w(user external lightning)

  schema "accounts" do
    field :name, :string
    field :kind, :string, default: "user"
    # How friends find the account, e.g. "lorenzo#4821". Made once, from the
    # name, when the account is created; it never changes, so a tag someone
    # was given keeps pointing at the same person after a rename.
    field :tag, :string
    # Never cast from input: granted only with `mix sats.admin`.
    field :admin, :boolean, default: false
    field :email, :string
    field :password, :string, virtual: true, redact: true
    field :password_hash, :string, redact: true
    field :reset_code_hash, :binary, redact: true
    # See SatsLedger.Signing. NULL until the person makes their 12 words.
    field :public_key, :binary
    # Ask for the PIN or passkey before each payment from the wallet.
    field :confirm_payments, :boolean, default: false

    timestamps(type: :utc_datetime)
  end

  @doc """
  Changeset for creating an account from outside input.

  Only `name` is cast. `kind` is never taken from input: an `"external"` or
  `"lightning"` account may go negative, so letting a client create one would let it mint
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

  @doc """
  Changeset for someone signing up: name, email and password. The email is
  stored lowercase so `Ana@x.com` and `ana@x.com` are one account.
  """
  def registration_changeset(account, attrs) do
    account
    |> cast(attrs, [:name, :email, :password])
    |> validate_required([:name, :email, :password])
    |> validate_length(:name, max: 255)
    |> update_change(:email, &(&1 |> String.trim() |> String.downcase()))
    |> validate_format(:email, ~r/^[^\s@]+@[^\s@]+\.[^\s@]+$/,
      message: "must be an email address"
    )
    |> validate_length(:email, max: 160)
    |> unique_constraint(:email)
    |> put_password_hash()
    |> put_tag()
    |> unique_constraint(:tag)
  end

  @doc "Changeset for a new password (from a reset link)."
  def password_changeset(account, attrs) do
    account
    |> cast(attrs, [:password])
    |> validate_required([:password])
    |> put_password_hash()
  end

  # At least 8 characters; at most 128 so a huge input cannot tie up the
  # server hashing it.
  defp put_password_hash(changeset) do
    changeset = validate_length(changeset, :password, min: 8, max: 128)

    case changeset do
      %{valid?: true, changes: %{password: password}} ->
        changeset
        |> put_change(:password_hash, SatsLedger.Password.hash(password))
        |> delete_change(:password)

      _ ->
        changeset
    end
  end

  @doc "Changeset for the owner changing their name or settings. The tag stays."
  def profile_changeset(account, attrs) do
    account
    |> cast(attrs, [:name, :confirm_payments])
    |> validate_required([:name])
    |> validate_length(:name, max: 255)
  end

  # The name boiled down to lowercase letters and digits, plus 4 random
  # digits so two people called Ana get different tags. NFD splits an
  # accented letter into the letter and its accent ("í" into "i" + "´"), so
  # the filter keeps "maria" from "María" instead of dropping the "í".
  defp put_tag(changeset) do
    base =
      (get_field(changeset, :name) || "")
      |> String.normalize(:nfd)
      |> String.downcase()
      |> String.replace(~r/[^a-z0-9]/, "")
      |> String.slice(0, 16)

    base = if base == "", do: "user", else: base
    put_change(changeset, :tag, "#{base}##{Enum.random(1000..9999)}")
  end
end
