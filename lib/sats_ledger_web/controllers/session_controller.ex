defmodule SatsLedgerWeb.SessionController do
  use SatsLedgerWeb, :controller

  alias SatsLedger.{Auth, Signing}
  alias SatsLedgerWeb.Session

  action_fallback SatsLedgerWeb.FallbackController

  @doc "Step 1 of signing in: a challenge for the wallet to sign."
  def challenge(conn, _params), do: json(conn, %{challenge: Session.challenge()})

  @doc "Step 2: the signed challenge, for a session token."
  def create(conn, %{"public_key" => public_key, "challenge" => challenge, "signature" => sig})
      when is_binary(challenge) do
    with {:ok, public_key} <- Signing.decode(public_key),
         {:ok, sig} <- Signing.decode(sig),
         {:ok, token, account} <- Session.sign_in(public_key, challenge, sig) do
      json(conn, %{token: token, account_id: account.id, name: account.name})
    else
      _ -> {:error, :unauthorized}
    end
  end

  def create(_conn, _params), do: {:error, :unauthorized}

  @doc """
  Setting up a new wallet: a one-time setup code (from the admin) and the
  public key made from the person's new 12 words.
  """
  def set_up(conn, %{"setup_code" => code, "public_key" => public_key}) do
    with {:ok, public_key} <- Signing.decode(public_key),
         {:ok, account} <- Auth.set_up(code, public_key) do
      json(conn, %{account_id: account.id, name: account.name})
    else
      :error -> {:error, :invalid_setup_code}
      error -> error
    end
  end

  def set_up(_conn, _params), do: {:error, :invalid_setup_code}
end
