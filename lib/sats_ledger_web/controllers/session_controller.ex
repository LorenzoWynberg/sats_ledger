defmodule SatsLedgerWeb.SessionController do
  @moduledoc """
  Signing up, signing in, setting a new password, and registering the
  wallet key made from the person's 12 words.
  """
  use SatsLedgerWeb, :controller

  alias SatsLedger.{Auth, Ledger, Signing}
  alias SatsLedgerWeb.{AccountJSON, Session}

  action_fallback SatsLedgerWeb.FallbackController

  @doc "Sign up: name, email, password, and an optional friend's invite."
  def register(conn, params) do
    with {:ok, inviter_id} <- invite(params["invite"]),
         {:ok, account} <- Auth.register(Map.take(params, ~w(name email password)), inviter_id) do
      conn |> put_status(:created) |> signed_in(account)
    end
  end

  @doc "Sign in with email and password."
  def create(conn, params) do
    with {:ok, account} <- Auth.sign_in(params["email"], params["password"]) do
      signed_in(conn, account)
    end
  end

  @doc "Who sent an invite, so the sign-up page can say so."
  def invite_info(conn, %{"token" => token}) do
    with {:ok, inviter_id} <- Session.inviter(token),
         {:ok, inviter} <- Ledger.get_account(inviter_id) do
      json(conn, %{name: inviter.name})
    end
  end

  @doc "A new password, with a reset code an admin made."
  def reset_password(conn, params) do
    with {:ok, account} <- Auth.reset_password(params["code"], Map.take(params, ["password"])) do
      signed_in(conn, account)
    end
  end

  @doc """
  The public key made from the person's new 12 words, registered once.
  Only the signed-in person may do this, from their wallet.
  """
  def wallet_key(conn, %{"public_key" => public_key}) do
    with {:session, id} <- conn.assigns.principal,
         {:ok, public_key} <- decode(public_key),
         {:ok, account} <- Auth.set_wallet_key(id, public_key) do
      json(conn, AccountJSON.show(%{account: account, balance: Ledger.balance(id)}))
    else
      {:error, _} = error -> error
      _ -> {:error, :forbidden}
    end
  end

  def wallet_key(_conn, _params), do: {:error, :invalid_signature}

  # No invite is fine; a bad or expired one is an error, so the person knows
  # they will not start as friends.
  defp invite(nil), do: {:ok, nil}
  defp invite(""), do: {:ok, nil}
  defp invite(token), do: Session.inviter(token)

  defp decode(value) do
    case Signing.decode(value) do
      {:ok, bytes} -> {:ok, bytes}
      :error -> {:error, :invalid_signature}
    end
  end

  defp signed_in(conn, account) do
    json(conn, %{token: Session.token(account.id), account_id: account.id})
  end
end
