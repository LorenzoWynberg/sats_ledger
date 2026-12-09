defmodule SatsLedger.LedgerFixtures do
  @moduledoc """
  Test helpers for accounts and payments.

  Every user account made here has an Ed25519 key pair derived from its id, so
  a test can sign a payment as the account's owner (as their wallet would)
  without keeping the private key anywhere.
  """

  alias SatsLedger.{Auth, Ledger, Repo, Signing}
  alias SatsLedger.Ledger.Account

  def account_fixture(attrs \\ %{}) do
    {:ok, account} =
      attrs
      |> Enum.into(%{name: "user #{System.unique_integer([:positive])}"})
      |> Ledger.create_account()

    {public_key, _private_key} = key_pair(account.id)
    account |> Ecto.Changeset.change(public_key: public_key) |> Repo.update!()
  end

  # Inserted directly: the public API refuses to create external accounts.
  def external_account_fixture do
    Repo.insert!(%Account{name: "external", kind: "external"})
  end

  # Inserted directly, like the external account. At most one may exist.
  def lightning_account_fixture do
    Repo.insert!(%Account{name: "lightning", kind: "lightning"})
  end

  @doc "The test key pair of an account: `{public_key, private_key}`."
  def key_pair(account_id) do
    :crypto.generate_key(:eddsa, :ed25519, :crypto.hash(:sha256, "test account #{account_id}"))
  end

  @doc "Signs `message` with the account's test private key."
  def sign(account_id, message) do
    {_public_key, private_key} = key_pair(account_id)
    :crypto.sign(:eddsa, :none, message, [private_key, :ed25519])
  end

  @doc """
  `Ledger.transfer/3` with the authorization the sender would bring: a
  deposit from the external account, otherwise the sender's signature.
  """
  def transfer(attrs, key), do: Ledger.transfer(attrs, key, authorization(attrs, key))

  def authorization(%{from_id: from_id, to_id: to_id, amount: amount}, key) do
    case Repo.get(Account, from_id) do
      %Account{kind: "external"} ->
        :deposit

      _user_or_missing ->
        {:signature, sign(from_id, Signing.payment_message(from_id, to_id, amount, key))}
    end
  end

  @doc "Moves `amount` sats from `external` into `account`, the way a deposit is made."
  def fund(%Account{} = external, %Account{} = account, amount) do
    {:ok, transfer} =
      Ledger.transfer(
        %{from_id: external.id, to_id: account.id, amount: amount},
        unique_key(),
        :deposit
      )

    transfer
  end

  @doc """
  An agent key for `account`, granted with the owner's signature. Returns
  `{token, key}`. With `lightning_daily_limit` the grant also lets it pay
  over Lightning.
  """
  def agent_key_fixture(%Account{id: id}, daily_limit \\ 1_000_000, lightning_daily_limit \\ nil) do
    nonce = Base.url_encode64(:crypto.strong_rand_bytes(16), padding: false)

    message =
      Signing.grant_message(id, "test agent", daily_limit, lightning_daily_limit || 0, nonce)

    {:ok, token, key} =
      Auth.create_agent_key(id, %{
        name: "test agent",
        daily_limit: daily_limit,
        lightning_daily_limit: lightning_daily_limit,
        nonce: nonce,
        signature: sign(id, message)
      })

    {token, key}
  end

  @doc """
  An agent key for `account` that may also pay over Lightning, up to
  `lightning_daily_limit` sats a day. The Lightning limit is set on the row
  directly rather than signed. Returns the key.
  """
  def lightning_key_fixture(%Account{} = account, lightning_daily_limit \\ 100_000) do
    {_token, key} = agent_key_fixture(account)
    key |> Ecto.Changeset.change(lightning_daily_limit: lightning_daily_limit) |> Repo.update!()
  end

  @doc "Makes every pair of the given accounts friends, so they can pay each other."
  def make_friends(accounts) do
    for a <- accounts, b <- accounts, a.id < b.id, do: SatsLedger.Friends.befriend(a.id, b.id)
    :ok
  end

  def unique_key, do: "key-#{System.unique_integer([:positive])}"
end
