defmodule SatsLedger.Lightning do
  @moduledoc """
  The money side of paying over Lightning.

  Each invoice an agent pays is one `SatsLedger.Lightning.Payment` row, and the
  sats move with ordinary ledger transfers keyed by the invoice's payment hash:

    * `reserve/2` debits the agent `amount + fee budget` to the lightning
      account (key `"ln:<hash>"`), BEFORE anything is paid.
    * `settle/2` records what the node said and gives back what was not spent
      (key `"ln:<hash>:refund"`): the unused fee budget on success, everything
      on failure.

  Because the ledger refuses a second transfer under a key it has seen,
  retrying either step can never debit or refund twice.

  Talking to the node (decode, pay, track) is not done here: see
  `SatsLedger.Lightning.Node` and `node/0`.
  """
  import Ecto.Query

  alias SatsLedger.{Ledger, Repo}
  alias SatsLedger.Auth.ApiKey
  alias SatsLedger.Ledger.Transfer
  alias SatsLedger.Lightning.{Node, Payment}

  # A payment in either of these has no final answer yet.
  @open ~w(reserving pending)

  @topic "lightning"

  @doc "The configured Lightning node module (`SatsLedger.Lightning.Node.impl/0`)."
  @spec node() :: module()
  def node, do: Node.impl()

  @doc """
  Subscribes the calling process to payment changes: it receives
  `{:lightning_payment, payment}` after each change commits.
  """
  def subscribe, do: Phoenix.PubSub.subscribe(SatsLedger.PubSub, @topic)

  @doc """
  Records a payment for `key` and debits the key's account for it, before
  anything is paid. `attrs` has `idempotency_key`, `url`, `macaroon`,
  `payment_request`, `payment_hash`, `amount_sat` and `fee_budget_sat`.

  Returns:

    * `{:ok, payment}`: a new payment, `"pending"`, debited. Pay it now.
    * `{:existing, payment}`: the key already made a payment under this
      idempotency key, for the same URL; nothing new was debited. Never pay
      again because of this answer: look at the payment's status instead.
    * `{:error, :idempotency_conflict}`: that idempotency key was used for a
      different URL.
    * `{:error, :payment_hash_taken}`: this invoice already belongs to another
      payment.
    * `{:error, reason}`: the debit was refused (`:lightning_not_allowed`,
      `:lightning_daily_limit_exceeded`, `:insufficient_funds`, ...). The row
      is kept as `"failed"` with that reason, so a retry gets the same answer.
    * `{:error, changeset}`: `attrs` were invalid; nothing was written.

  The steps run in this order, each committing on its own:

    1. insert the row as `"reserving"`;
    2. debit with `Ledger.transfer/3` (its own transaction, its own PubSub
       announcement);
    3. mark the row `"pending"`.

  Inserting the row first is what makes two calls with the same idempotency
  key safe at the same moment: the unique index lets one insert win, and the
  other waits for it and lands on the `{:existing, _}` path without ever
  reaching the debit. A crash between the steps leaves a `"reserving"` row
  and no payment (nothing is paid before step 3); the reconciler settles it
  with `settle(payment, :never_paid)`.
  """
  @spec reserve(ApiKey.t(), map()) ::
          {:ok, Payment.t()}
          | {:existing, Payment.t()}
          | {:error, atom() | Ecto.Changeset.t()}
  def reserve(%ApiKey{} = key, attrs) do
    changeset = Payment.changeset(%Payment{api_key_id: key.id}, attrs)

    case Repo.insert(changeset) do
      {:ok, payment} -> debit(key, payment)
      {:error, changeset} -> already_taken(key, changeset)
    end
  end

  defp debit(key, payment) do
    attrs = %{
      from_id: key.account_id,
      to_id: Ledger.lightning_account!().id,
      amount: payment.amount_sat + payment.fee_budget_sat
    }

    case Ledger.transfer(attrs, debit_key(payment), {:lightning, key}) do
      {:ok, transfer} ->
        {:ok, update_open!(payment, status: "pending", debit_transfer_id: transfer.id)}

      {:error, reason} ->
        update_open!(payment, status: "failed", failure_reason: inspect_reason(reason))
        {:error, reason}
    end
  end

  # The insert hit a unique index (or the attrs were invalid). The agent's
  # own idempotency key is checked first: a retry of the same call must get
  # its payment back even though the payment hash matches too.
  defp already_taken(key, changeset) do
    idempotency_key = Ecto.Changeset.get_field(changeset, :idempotency_key)
    url = Ecto.Changeset.get_field(changeset, :url)

    cond do
      not unique_violation?(changeset) ->
        {:error, changeset}

      existing = get(key.id, idempotency_key) ->
        if existing.url == url, do: {:existing, existing}, else: {:error, :idempotency_conflict}

      true ->
        {:error, :payment_hash_taken}
    end
  end

  defp unique_violation?(changeset) do
    Enum.any?(changeset.errors, fn {_field, {_msg, opts}} -> opts[:constraint] == :unique end)
  end

  @doc """
  Records the node's answer for `payment` and refunds what was not spent.

    * `{:succeeded, %{preimage:, fee_msat:}}`: stores the preimage and fee;
      the ledger keeps `fee_sat` (`fee_msat` rounded up to a whole sat) and
      refunds `fee_budget_sat - fee_sat`.
    * `{:failed, reason}`: refunds the whole debit; status `"failed"`.
    * `:never_paid`: the reconciler's answer for a payment the node never
      started; same as a failure.
    * `:in_flight`: no answer yet; nothing changes.

  Safe to call any number of times, from the request and the reconciler at
  once: a payment that already has a final status is returned as it is, the
  refund's idempotency key stops a second refund, and the status is only
  ever written onto a row that is still open (see `update_open!/2`).
  """
  @spec settle(Payment.t(), Node.outcome() | :never_paid) :: {:ok, Payment.t()}
  def settle(%Payment{} = payment, outcome) do
    payment = Repo.get!(Payment, payment.id)

    cond do
      payment.status not in @open -> {:ok, payment}
      outcome == :in_flight -> {:ok, payment}
      true -> close(payment, outcome)
    end
  end

  defp close(payment, {:succeeded, %{preimage: preimage, fee_msat: fee_msat}}) do
    # The ledger only knows whole sats; round the fee up so the lightning
    # account never shows less than the node actually paid out.
    fee_sat = div(fee_msat + 999, 1000)

    finish(payment, payment.fee_budget_sat - fee_sat,
      status: "succeeded",
      preimage: preimage,
      fee_msat: fee_msat,
      fee_sat: fee_sat
    )
  end

  defp close(payment, {:failed, reason}), do: fail(payment, reason)
  defp close(payment, :never_paid), do: fail(payment, "never paid")

  # Everything that was debited comes back. A `reserving` row may or may not
  # have been debited (a crash between the steps of reserve/2), so the ledger
  # is asked rather than the row.
  defp fail(payment, reason) do
    refund = if debited?(payment), do: payment.amount_sat + payment.fee_budget_sat, else: 0
    finish(payment, refund, status: "failed", failure_reason: reason)
  end

  defp debited?(%Payment{debit_transfer_id: id}) when is_integer(id), do: true

  defp debited?(payment),
    do: Repo.exists?(from t in Transfer, where: t.idempotency_key == ^debit_key(payment))

  # Refund first, then close the row. If we crash in between, the row is
  # still open, so the reconciler settles it again: the refund replays under
  # its idempotency key (writing nothing) and the row is closed then.
  defp finish(payment, refund, changes) when refund > 0 do
    key = Repo.get!(ApiKey, payment.api_key_id)

    attrs = %{
      from_id: Ledger.lightning_account!().id,
      to_id: key.account_id,
      amount: refund
    }

    case Ledger.transfer(attrs, refund_key(payment), {:lightning_refund, key}) do
      {:ok, transfer} ->
        {:ok, update_open!(payment, [{:refund_transfer_id, transfer.id} | changes])}

      # Another settle already refunded a DIFFERENT amount, i.e. it settled
      # this payment with another outcome first. Its answer stands.
      {:error, :idempotency_conflict} ->
        {:ok, Repo.get!(Payment, payment.id)}
    end
  end

  defp finish(payment, _no_refund, changes), do: {:ok, update_open!(payment, changes)}

  # Writes `changes` only if the row is still open, in one UPDATE ... WHERE
  # status IN ('reserving', 'pending'). Two settles racing on one row both
  # run it, but Postgres applies one UPDATE to a row at a time and the second
  # then sees the new status, matches nothing, and changes nothing. Returns
  # the row as it now stands, and announces it only if it changed.
  defp update_open!(payment, changes) do
    changes = Keyword.put(changes, :updated_at, DateTime.utc_now(:second))

    query =
      from p in Payment,
        where: p.id == ^payment.id and p.status in @open,
        select: p

    case Repo.update_all(query, set: changes) do
      {1, [updated]} -> announce(updated)
      {0, []} -> Repo.get!(Payment, payment.id)
    end
  end

  # Called after the UPDATE has committed (update_all outside a transaction
  # commits on its own), so a subscriber reading the database sees it.
  defp announce(payment) do
    Phoenix.PubSub.broadcast(SatsLedger.PubSub, @topic, {:lightning_payment, payment})
    payment
  end

  defp debit_key(payment), do: "ln:" <> payment.payment_hash
  defp refund_key(payment), do: "ln:" <> payment.payment_hash <> ":refund"

  defp inspect_reason(reason) when is_atom(reason), do: Atom.to_string(reason)
  defp inspect_reason(reason), do: inspect(reason)

  @doc "The key's payment under `idempotency_key`, or `nil`."
  @spec get(integer(), String.t()) :: Payment.t() | nil
  def get(api_key_id, idempotency_key),
    do: Repo.get_by(Payment, api_key_id: api_key_id, idempotency_key: idempotency_key)

  @doc """
  Payments still `"reserving"` or `"pending"` that nothing has touched for
  `older_than_seconds`: the ones the reconciler should settle.
  """
  @spec doubtful(non_neg_integer()) :: [Payment.t()]
  def doubtful(older_than_seconds) do
    cutoff = DateTime.add(DateTime.utc_now(), -older_than_seconds, :second)

    Repo.all(
      from p in Payment,
        where: p.status in @open and p.updated_at < ^cutoff,
        order_by: p.id
    )
  end

  @doc "The latest `limit` payments, newest first."
  @spec recent(pos_integer()) :: [Payment.t()]
  def recent(limit) do
    Repo.all(from p in Payment, order_by: [desc: p.inserted_at, desc: p.id], limit: ^limit)
  end
end
