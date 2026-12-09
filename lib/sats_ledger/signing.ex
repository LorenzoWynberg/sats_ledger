defmodule SatsLedger.Signing do
  @moduledoc """
  The messages a person's wallet signs, and checking those signatures.

  Each account has an Ed25519 key pair made in the person's browser from their
  12 words. The server stores only the public key, so it can check a signature
  but never make one: it cannot move sats out of an account on its own, and
  neither can an admin or anyone who copies the database.

  Every message starts with a line naming what it is for, so a signature made
  for one purpose (signing in) is never accepted for another (a payment).
  Keys and signatures travel as unpadded base64url.
  """

  @doc "What a wallet signs to send a payment. The idempotency key makes each signature single-use."
  def payment_message(from_id, to_id, amount, idempotency_key) do
    "sats_ledger payment v1\nfrom:#{from_id}\nto:#{to_id}\namount:#{amount}\nkey:#{idempotency_key}"
  end

  @doc """
  What a wallet signs to let an agent key spend up to `daily_limit` sats a day
  to friends, and up to `lightning_daily_limit` sats a day over Lightning
  (`0` when the agent may not pay over Lightning).

  Only v2 is produced. Keys granted under v1 keep working: a grant's
  signature is checked once, when the key is created, and never again.
  `priv/playground/keys.js` builds the same text byte for byte.
  """
  def grant_message(account_id, name, daily_limit, lightning_daily_limit, nonce) do
    "sats_ledger agent grant v2\naccount:#{account_id}\nname:#{name}\ndaily_limit:#{daily_limit}" <>
      "\nlightning_daily_limit:#{lightning_daily_limit}\nnonce:#{nonce}"
  end

  @doc "Whether `signature` is `public_key`'s signature of `message`. Malformed input is just false."
  @spec valid?(binary(), binary() | nil, binary() | nil) :: boolean()
  def valid?(message, <<_::512>> = signature, <<_::256>> = public_key) do
    :crypto.verify(:eddsa, :none, message, signature, [public_key, :ed25519])
  end

  def valid?(_message, _signature, _public_key), do: false

  @doc "Decodes an unpadded base64url string; `:error` for anything else."
  def decode(value) when is_binary(value), do: Base.url_decode64(value, padding: false)
  def decode(_value), do: :error
end
