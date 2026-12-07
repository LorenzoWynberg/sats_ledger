defmodule SatsLedgerWeb.TransferController do
  use SatsLedgerWeb, :controller

  alias SatsLedger.Ledger

  # Error responses are handled inline for now; #5 moves them into one
  # FallbackController shared by every API controller.

  def create(conn, params) do
    case get_req_header(conn, "idempotency-key") do
      [key | _] when key != "" ->
        attrs = %{from_id: params["from_id"], to_id: params["to_id"], amount: params["amount"]}
        respond(conn, Ledger.transfer(attrs, key))

      _ ->
        error(conn, :bad_request, "Idempotency-Key header is required")
    end
  end

  # 201 for a new transfer; 200 when the key was already used and the stored
  # transfer is returned unchanged.
  defp respond(conn, {:ok, transfer}) do
    conn
    |> put_status(if transfer.replayed, do: :ok, else: :created)
    |> render(:show, transfer: transfer)
  end

  defp respond(conn, {:error, %Ecto.Changeset{} = changeset}) do
    conn
    |> put_status(:unprocessable_entity)
    |> render(:errors, changeset: changeset)
  end

  defp respond(conn, {:error, :not_found}), do: error(conn, :not_found, "not_found")

  defp respond(conn, {:error, reason}) when reason in [:insufficient_funds, :same_account],
    do: error(conn, :unprocessable_entity, Atom.to_string(reason))

  defp error(conn, status, detail) do
    conn
    |> put_status(status)
    |> json(%{errors: %{detail: detail}})
  end
end
