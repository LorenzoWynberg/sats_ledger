defmodule SatsLedgerWeb.Session do
  @moduledoc """
  Session and invite tokens.

  A person signs in with their email and password and gets a session token.
  A session reads their account and does everyday things (friends, their
  name), but it cannot spend: every payment carries its own signature, made
  with the key from their 12 words (see `SatsLedger.Ledger.transfer/3`). So a
  stolen password or session token shows balances, but moves nothing.

  An invite token is a friend's invitation to sign up: whoever signs up with
  it starts as that friend's friend.

  Both are `Phoenix.Token`s: signed by the server and timestamped, so nothing
  is stored for them. A session is good for twelve hours, an invite for a week.
  """

  @session_age 12 * 3600
  @invite_age 7 * 24 * 3600

  @doc "A session token for the account."
  def token(account_id), do: Phoenix.Token.sign(SatsLedgerWeb.Endpoint, "session", account_id)

  @doc """
  The principal a session token belongs to.

  The token only proves the server signed it; the account may have been
  deleted since (a reset database, say). A token for a missing account is
  treated as no session at all, so the wallet signs out instead of stalling.
  """
  def verify(token) do
    with {:ok, account_id} <-
           Phoenix.Token.verify(SatsLedgerWeb.Endpoint, "session", token, max_age: @session_age),
         {:ok, _account} <- SatsLedger.Ledger.get_account(account_id) do
      {:ok, {:session, account_id}}
    else
      {:error, _} -> {:error, :unauthorized}
    end
  end

  @doc "An invite to sign up as `inviter_id`'s friend."
  def invite(inviter_id), do: Phoenix.Token.sign(SatsLedgerWeb.Endpoint, "invite", inviter_id)

  @doc "The inviter of an invite token, or `:invalid_invite`."
  def inviter(token) when is_binary(token) do
    case Phoenix.Token.verify(SatsLedgerWeb.Endpoint, "invite", token, max_age: @invite_age) do
      {:ok, inviter_id} -> {:ok, inviter_id}
      {:error, _} -> {:error, :invalid_invite}
    end
  end

  def inviter(_token), do: {:error, :invalid_invite}

  @doc "The link that opens the sign-up page with an invite."
  def invite_url(inviter_id), do: SatsLedgerWeb.Endpoint.url() <> "/#join=" <> invite(inviter_id)

  @doc "The link that opens the new-password page with a reset code."
  def reset_url(code), do: SatsLedgerWeb.Endpoint.url() <> "/#reset=" <> code
end
