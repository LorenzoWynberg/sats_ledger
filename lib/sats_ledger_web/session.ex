defmodule SatsLedgerWeb.Session do
  @moduledoc """
  Signing in to a wallet: no password and no key from the server. The wallet
  proves it holds the account's private key by signing a fresh challenge, and
  gets a session token for reading.

  A session can read the account but cannot spend: every payment carries its
  own signature (see `SatsLedger.Ledger.transfer/3`). So a stolen session
  token shows balances, but moves nothing.

  Challenges and sessions are `Phoenix.Token`s: signed by the server and
  timestamped, so nothing is stored for them. A challenge is good for five
  minutes, a session for twelve hours.
  """
  alias SatsLedger.{Auth, Signing}

  @challenge_age 300
  @session_age 12 * 3600

  @doc "A fresh challenge for a wallet to sign."
  def challenge do
    Phoenix.Token.sign(SatsLedgerWeb.Endpoint, "challenge", :crypto.strong_rand_bytes(16))
  end

  @doc "Checks a signed challenge and returns `{:ok, session_token, account}`."
  def sign_in(public_key, challenge, signature) do
    with {:ok, _} <-
           Phoenix.Token.verify(SatsLedgerWeb.Endpoint, "challenge", challenge,
             max_age: @challenge_age
           ),
         {:ok, account} <- Auth.account_for_key(public_key),
         true <- Signing.valid?(Signing.sign_in_message(challenge), signature, public_key) do
      {:ok, Phoenix.Token.sign(SatsLedgerWeb.Endpoint, "session", account.id), account}
    else
      _ -> {:error, :unauthorized}
    end
  end

  @doc "The account id a session token belongs to."
  def verify(token) do
    case Phoenix.Token.verify(SatsLedgerWeb.Endpoint, "session", token, max_age: @session_age) do
      {:ok, account_id} -> {:ok, {:session, account_id}}
      {:error, _} -> {:error, :unauthorized}
    end
  end
end
