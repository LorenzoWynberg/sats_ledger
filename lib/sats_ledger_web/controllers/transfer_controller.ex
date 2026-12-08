defmodule SatsLedgerWeb.TransferController do
  use SatsLedgerWeb, :controller

  alias SatsLedger.{Auth, Ledger, Signing}

  # Any `{:error, _}` an action returns is rendered by the FallbackController.
  action_fallback SatsLedgerWeb.FallbackController

  # Every transfer, or with `account_id` only those into or out of that
  # account (an unknown account is a 404, as for entries). Anyone but an admin
  # always gets their own account's transfers only.
  def index(conn, params) do
    principal = conn.assigns.principal
    account_id = Auth.account_id(principal) || params["account_id"]

    with {:ok, opts} <- account_filter(account_id) do
      transfers =
        Ledger.list_transfers([limit: SatsLedgerWeb.Limit.parse(params["limit"])] ++ opts)

      render(conn, :index, transfers: transfers)
    end
  end

  defp account_filter(nil), do: {:ok, []}

  defp account_filter(id) do
    with {:ok, account} <- Ledger.get_account(id), do: {:ok, [account_id: account.id]}
  end

  def create(conn, params) do
    attrs = %{from_id: params["from_id"], to_id: params["to_id"], amount: params["amount"]}

    with {:ok, key} <- idempotency_key(conn),
         {:ok, authorization} <- authorization(conn.assigns.principal, params, attrs, key),
         {:ok, transfer} <- Ledger.transfer(attrs, key, authorization) do
      # 201 for a new transfer; 200 when the key was already used for this
      # same request (same sender, receiver and amount) and the stored
      # transfer is returned unchanged. A different request under a used key
      # never gets here: Ledger.transfer/3 returns :idempotency_conflict,
      # which the FallbackController renders as 422.
      conn
      |> put_status(if transfer.replayed, do: :ok, else: :created)
      |> render(:show, transfer: transfer)
    end
  end

  # What lets this caller move the sats; Ledger.transfer/3 checks it.
  #   admin key:     deposits only (from the external account)
  #   wallet:        the owner's signature of this payment, in "signature"
  #   admin wallet:  also deposits, each signed by the admin's wallet
  #   agent:         its key, within the limit the owner granted
  defp authorization({:admin, _key}, _params, _attrs, _idempotency_key), do: {:ok, :deposit}
  defp authorization({:agent, key}, _params, _attrs, _idempotency_key), do: {:ok, {:agent, key}}

  defp authorization({:session, _account_id} = principal, params, attrs, key) do
    with {:ok, sig} <- decode(params["signature"]) do
      if from_external?(attrs.from_id) do
        with :ok <- Auth.authorize_signed_deposit(principal, attrs, key, sig), do: {:ok, :deposit}
      else
        {:ok, {:signature, sig}}
      end
    end
  end

  defp decode(value) do
    case Signing.decode(value) do
      {:ok, sig} -> {:ok, sig}
      :error -> {:error, :invalid_signature}
    end
  end

  defp from_external?(id) do
    match?({:ok, %{kind: "external"}}, Ledger.get_account(id))
  end

  defp idempotency_key(conn) do
    case get_req_header(conn, "idempotency-key") do
      # A header can carry any bytes. Postgres rejects a string that is not
      # valid UTF-8 and the request would crash with a 500, so refuse it here.
      [key | _] when key != "" ->
        if String.valid?(key), do: {:ok, key}, else: {:error, :invalid_idempotency_key}

      _ ->
        {:error, :missing_idempotency_key}
    end
  end
end
