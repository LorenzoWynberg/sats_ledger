defmodule SatsLedgerWeb.FallbackController do
  @moduledoc """
  Turns `{:error, reason}` into a JSON error response.

  `action_fallback` (set in a controller) tells Phoenix: if an action returns
  something other than a `conn`, such as `{:error, :not_found}`, hand that value
  to `call/2` here. Controllers can then return errors and never render them.

  Every body has one shape: `{"errors": ...}`.
  """
  use SatsLedgerWeb, :controller

  def call(conn, {:error, %Ecto.Changeset{} = changeset}) do
    conn
    |> put_status(:unprocessable_entity)
    |> put_view(json: SatsLedgerWeb.ChangesetJSON)
    |> render(:error, changeset: changeset)
  end

  def call(conn, {:error, :not_found}), do: error(conn, :not_found, :not_found)

  def call(conn, {:error, :unauthorized}), do: error(conn, :unauthorized, :unauthorized)

  def call(conn, {:error, reason}) when reason in [:already_set_up, :key_in_use],
    do: error(conn, :conflict, reason)

  # The key is valid but may not do this (another account's data, or an
  # admin-only action).
  def call(conn, {:error, :forbidden}), do: error(conn, :forbidden, :forbidden)

  def call(conn, {:error, :missing_idempotency_key}),
    do: error(conn, :bad_request, :missing_idempotency_key)

  def call(conn, {:error, :invalid_idempotency_key}),
    do: error(conn, :bad_request, :invalid_idempotency_key)

  def call(conn, {:error, reason})
      when reason in [
             :insufficient_funds,
             :same_account,
             :idempotency_conflict,
             :invalid_signature,
             :daily_limit_exceeded,
             :invalid_reset_code,
             :invalid_invite,
             :invalid_grant,
             :not_a_friend,
             :invalid_pin,
             :pin_locked
           ],
      do: error(conn, :unprocessable_entity, reason)

  def call(conn, {:error, :not_ready}), do: error(conn, :service_unavailable, :not_ready)

  # The body is {"errors": {"detail": "<reason as a string>"}}.
  defp error(conn, status, reason) do
    conn
    |> put_status(status)
    |> json(%{errors: %{detail: Atom.to_string(reason)}})
  end
end
