defmodule SatsLedger.Ledger do
  @moduledoc """
  A double-entry ledger of sats.

  Accounts never store a balance. Every transfer writes two entries, `-amount`
  on the sender and `+amount` on the receiver, and an account's balance is the
  sum of its entries. Because nothing is stored twice, a balance can never
  disagree with the history that produced it, and all entries sum to 0.
  """
  import Ecto.Query

  alias Ecto.Multi
  alias SatsLedger.{Friends, Repo, Signing}
  alias SatsLedger.Auth.ApiKey
  alias SatsLedger.Ledger.{Account, Entry, Transfer}

  # Ids are Postgres bigints; a larger integer cannot even be sent in a query.
  # Transfer owns the bound so both modules agree on it.
  @max_id Transfer.max_id()

  @doc """
  Creates a user account. See `Account.changeset/2` for why `kind` cannot be
  chosen here.
  """
  @spec create_account(map(), (Account.t(), map() -> Ecto.Changeset.t())) ::
          {:ok, Account.t()} | {:error, Ecto.Changeset.t()}
  def create_account(attrs, changeset \\ &Account.changeset/2, tries \\ 5) do
    case %Account{} |> changeset.(attrs) |> Repo.insert() do
      # The random part of the tag was taken: draw again.
      {:error, %Ecto.Changeset{errors: [tag: _]}} when tries > 1 ->
        create_account(attrs, changeset, tries - 1)

      result ->
        result
    end
  end

  @doc "Changes an account's name or settings. Its tag stays the same."
  @spec update_profile(integer(), map()) ::
          {:ok, Account.t()} | {:error, :not_found | Ecto.Changeset.t()}
  def update_profile(account_id, attrs) do
    with {:ok, account} <- get_account(account_id) do
      account |> Account.profile_changeset(attrs) |> Repo.update()
    end
  end

  @doc """
  Fetches an account by id. An id that is not a positive bigint (such as
  `"abc"` from a URL, or `nil`) is simply not found.
  """
  @spec get_account(term()) :: {:ok, Account.t()} | {:error, :not_found}
  def get_account(id) do
    with {:ok, id} when is_integer(id) and id in 1..@max_id <- Ecto.Type.cast(:id, id),
         %Account{} = account <- Repo.get(Account, id) do
      {:ok, account}
    else
      _ -> {:error, :not_found}
    end
  end

  @doc """
  The lightning account: sats that left the ledger through our Lightning
  node. Made by the seeds (or a test fixture), never from input; raises if it
  is missing.
  """
  @spec lightning_account!() :: Account.t()
  def lightning_account!, do: Repo.one!(from a in Account, where: a.kind == "lightning")

  @doc """
  Every account with its balance, oldest first, as `{account, balance}` pairs;
  or only the accounts in `ids`.

  One query: a LEFT JOIN keeps accounts that have no entries yet (their SUM is
  NULL, which coalesce turns into 0), and GROUP BY sums each account's entries.
  """
  @spec list_accounts(:all | [integer()]) :: [{Account.t(), integer()}]
  def list_accounts(ids \\ :all) do
    query = if ids == :all, do: Account, else: from(a in Account, where: a.id in ^ids)

    Repo.all(
      from a in query,
        left_join: e in Entry,
        on: e.account_id == a.id,
        group_by: a.id,
        order_by: a.id,
        select: {a, type(coalesce(sum(e.amount), 0), :integer)}
    )
  end

  @doc """
  The sum of every entry in the ledger. Each transfer writes one entry out
  and one equal entry in, so this is always 0; anything else is a bug.
  """
  @spec entries_total() :: integer()
  def entries_total do
    Repo.one(from e in Entry, select: type(coalesce(sum(e.amount), 0), :integer))
  end

  @doc """
  The account's balance in sats: the sum of its entries, 0 when it has none.
  """
  @spec balance(integer()) :: integer()
  def balance(account_id), do: Repo.one(balance_query(account_id))

  @doc """
  The account's entries, newest first. `opts` takes `:limit` (a positive
  integer; no limit when omitted).

  `inserted_at` only has one-second precision, so entries written in the same
  second tie; `id` (which always grows) breaks the tie, keeping the order stable.
  """
  @spec list_entries(integer(), keyword()) :: [Entry.t()]
  def list_entries(account_id, opts \\ []) do
    query =
      from e in Entry,
        where: e.account_id == ^account_id,
        order_by: [desc: e.inserted_at, desc: e.id]

    query =
      case Keyword.get(opts, :limit) do
        nil -> query
        limit -> limit(query, ^limit)
      end

    Repo.all(query)
  end

  @doc """
  Transfers, newest first. `opts` takes `:account_id` (only transfers into or
  out of that account), `:type` and `:limit` (no limit when omitted).

  `:type` is one of:

    * `:deposit`: out of the external account (sats coming in).
    * `:lightning`: into or out of the lightning account (an agent paying an
      invoice, or the refund of what it did not spend).
    * `:payment`: everything else, i.e. sats moving between people.
  """
  @spec list_transfers(keyword()) :: [Transfer.t()]
  def list_transfers(opts \\ []) do
    query = from t in Transfer, order_by: [desc: t.inserted_at, desc: t.id]

    query =
      case Keyword.get(opts, :account_id) do
        nil -> query
        id -> where(query, [t], t.from_account_id == ^id or t.to_account_id == ^id)
      end

    # The type is read off the accounts at either end: a deposit leaves the
    # external account, a Lightning transfer touches the lightning account,
    # and a payment touches neither.
    external_ids = from a in Account, where: a.kind == "external", select: a.id
    lightning_ids = from a in Account, where: a.kind == "lightning", select: a.id

    query =
      case Keyword.get(opts, :type) do
        nil ->
          query

        :deposit ->
          where(query, [t], t.from_account_id in subquery(external_ids))

        :lightning ->
          where(
            query,
            [t],
            t.from_account_id in subquery(lightning_ids) or
              t.to_account_id in subquery(lightning_ids)
          )

        :payment ->
          where(
            query,
            [t],
            t.from_account_id not in subquery(external_ids) and
              t.from_account_id not in subquery(lightning_ids) and
              t.to_account_id not in subquery(lightning_ids)
          )
      end

    query =
      case Keyword.get(opts, :limit) do
        nil -> query
        limit -> limit(query, ^limit)
      end

    Repo.all(query)
  end

  @doc """
  Moves `amount` sats from `from_id` to `to_id`, at most once per
  `idempotency_key`, if `authorization` allows it.

  There is no way to move sats without one of these, and each is checked
  inside the transaction, under the same lock as the funds check:

    * `:deposit`: sats entering from the external account (an admin's call).
    * `{:signature, signature}`: the sender's own signature of this payment
      (`Signing.payment_message/4`), made in their wallet. Only the sender
      can make it, so the server cannot send from an account by itself.
    * `{:agent, api_key}`: an agent key the sender granted, for its own
      account, within the daily limit the sender signed.
    * `{:lightning, api_key}`: that agent paying over Lightning. The sender
      is the key's account and the receiver must be the lightning account
      (`lightning_account!/0`); it counts against the key's
      `lightning_daily_limit`, not its `daily_limit`, and needs no friendship.
    * `{:lightning_refund, api_key}`: sats coming back from a Lightning
      payment (an unused fee budget, a failed payment): from the lightning
      account to the key's account.

  Calling it again with a key that has already been used writes nothing.
  If the request is the same one (same sender, receiver and amount) it
  returns the transfer stored under that key, with `replayed: true`; if it
  differs it returns `{:error, :idempotency_conflict}`.
  """
  @type authorization ::
          :deposit
          | {:signature, binary()}
          | {:agent, ApiKey.t()}
          | {:lightning, ApiKey.t()}
          | {:lightning_refund, ApiKey.t()}

  @spec transfer(%{from_id: term(), to_id: term(), amount: term()}, String.t(), authorization()) ::
          {:ok, Transfer.t()}
          | {:error,
             :not_found
             | :insufficient_funds
             | :same_account
             | :idempotency_conflict
             | :forbidden
             | :invalid_signature
             | :daily_limit_exceeded
             | :lightning_not_allowed
             | :lightning_daily_limit_exceeded
             | Ecto.Changeset.t()}
  def transfer(attrs, idempotency_key, authorization) do
    # :telemetry.span/3 runs the function and emits events around it:
    #   [:sats_ledger, :transfer, :start]     before, with the start metadata
    #   [:sats_ledger, :transfer, :stop]      after, with `duration` and the
    #                                         stop metadata the function returns
    #   [:sats_ledger, :transfer, :exception] instead of :stop if it raises
    # The function returns `{result, stop_metadata}`; `result` is passed back
    # to our caller unchanged.
    :telemetry.span([:sats_ledger, :transfer], %{amount: attrs[:amount]}, fn ->
      result = attrs |> do_transfer(idempotency_key, authorization) |> announce()
      {result, stop_metadata(result)}
    end)
  end

  @topic "ledger"

  @doc """
  Subscribes the calling process to new transfers: it receives
  `{:transfer, transfer}` after each one commits. Replays are not announced,
  since they move nothing.
  """
  def subscribe, do: Phoenix.PubSub.subscribe(SatsLedger.PubSub, @topic)

  # Runs after the transaction has committed, so a subscriber that reads the
  # database at once already sees the new rows.
  defp announce({:ok, %Transfer{replayed: false} = transfer} = result) do
    Phoenix.PubSub.broadcast(SatsLedger.PubSub, @topic, {:transfer, transfer})
    result
  end

  defp announce(result), do: result

  # Metadata for the :stop event. Every outcome maps to an atom (a changeset
  # becomes :invalid) so a metric tagged by `result` has few distinct values.
  defp stop_metadata({:ok, %Transfer{replayed: replayed}}),
    do: %{result: :ok, replayed: replayed}

  defp stop_metadata({:error, %Ecto.Changeset{}}), do: %{result: :invalid}
  defp stop_metadata({:error, reason}) when is_atom(reason), do: %{result: reason}

  defp do_transfer(attrs, idempotency_key, authorization) do
    # An agent's payments (and Lightning refunds) are tagged with its key,
    # which its daily limits sum.
    api_key_id =
      case authorization do
        {:agent, %ApiKey{id: id}} -> id
        {:lightning, %ApiKey{id: id}} -> id
        {:lightning_refund, %ApiKey{id: id}} -> id
        _ -> nil
      end

    changeset =
      Transfer.changeset(%Transfer{idempotency_key: idempotency_key, api_key_id: api_key_id}, %{
        from_account_id: attrs[:from_id],
        to_account_id: attrs[:to_id],
        amount: attrs[:amount]
      })

    with {:ok, transfer} <- Ecto.Changeset.apply_action(changeset, :insert),
         :ok <- check_different_accounts(transfer) do
      changeset
      |> transfer_multi(transfer, authorization)
      |> Repo.transact()
      |> handle_result(transfer)
    end
  end

  defp check_different_accounts(%Transfer{from_account_id: id, to_account_id: id}),
    do: {:error, :same_account}

  defp check_different_accounts(_transfer), do: :ok

  # Dialyzer on Erlang/OTP 29 flags every `Multi.new()` call: Ecto builds the
  # struct with an opaque `MapSet` inside, which that release's checker reads
  # as a mismatch. That warning is a false positive in Ecto, not here, so it
  # is turned off for this one function and only for opaque types.
  @dialyzer {:no_opaque, transfer_multi: 3}

  # The whole transfer is one database transaction: if any step returns an
  # error, everything before it is rolled back and nothing is written.
  defp transfer_multi(changeset, transfer, authorization) do
    %Transfer{from_account_id: from_id, to_account_id: to_id, amount: amount} = transfer

    Multi.new()
    |> Multi.run(:accounts, fn repo, _ -> lock_accounts(repo, from_id, to_id) end)
    |> Multi.run(:replay, fn repo, _ -> check_replay(repo, transfer.idempotency_key) end)
    |> Multi.run(:authorize, fn repo, %{accounts: accounts} ->
      from = Map.fetch!(accounts, from_id)
      to = Map.fetch!(accounts, to_id)
      authorize(repo, from, to, transfer, authorization)
    end)
    |> Multi.run(:friends, fn repo, %{authorize: how} ->
      check_friends(repo, how, from_id, to_id)
    end)
    |> Multi.run(:funds, fn repo, %{accounts: accounts} ->
      check_funds(repo, Map.fetch!(accounts, from_id), amount)
    end)
    |> Multi.insert(:transfer, changeset)
    |> Multi.insert(:debit, fn %{transfer: t} ->
      %Entry{account_id: t.from_account_id, transfer_id: t.id, amount: -t.amount}
    end)
    |> Multi.insert(:credit, fn %{transfer: t} ->
      %Entry{account_id: t.to_account_id, transfer_id: t.id, amount: t.amount}
    end)
  end

  # Locks both accounts' rows until the transaction ends, so no other transfer
  # touching either account can run its own funds check or write entries
  # meanwhile. (Plain reads such as balance/1 take no lock and are not blocked.)
  #
  # Every Lightning payment and refund locks the one lightning account, so
  # they run one at a time across all agents. That is the same trade-off as
  # deposits and the external account: simple and always correct, at the cost
  # of throughput on that one hot row.
  #
  # Both rows are locked in ONE query, ordered by id. If two transfers between
  # the same accounts ran in opposite directions and each locked its own
  # sender first, each would hold one lock and wait forever for the other's
  # (a deadlock). Taking the locks in id order means both always ask for the
  # lower id first, so one simply waits for the other to finish.
  defp lock_accounts(repo, from_id, to_id) do
    accounts =
      repo.all(
        from a in Account,
          where: a.id in ^[from_id, to_id],
          order_by: a.id,
          lock: "FOR UPDATE"
      )

    case accounts do
      [_, _] -> {:ok, Map.new(accounts, &{&1.id, &1})}
      _ -> {:error, :not_found}
    end
  end

  # A retry for the same accounts that arrives while the first request is
  # still running blocks on the locks above. Once it gets them the first
  # request has committed, so the transfer it stored is visible here and is
  # returned instead of running the funds check again (which the first request
  # may have just used up). Retries touching other accounts do not wait on
  # these locks; the unique index catches them (see handle_result/2).
  #
  # The stored transfer is handed back as-is; handle_result/2 compares it with
  # this request (see replay/2) before calling it a replay.
  defp check_replay(repo, idempotency_key) do
    case repo.get_by(Transfer, idempotency_key: idempotency_key) do
      nil -> {:ok, nil}
      existing -> {:error, {:replayed, existing}}
    end
  end

  # Runs after the replay check, so a retry of a payment already made is
  # answered as a replay and never counted twice against an agent's limit.
  defp authorize(_repo, %Account{kind: "external"}, _to, _transfer, :deposit),
    do: {:ok, :deposit}

  defp authorize(
         _repo,
         %Account{kind: "user", public_key: public_key},
         _to,
         transfer,
         {:signature, sig}
       ) do
    message =
      Signing.payment_message(
        transfer.from_account_id,
        transfer.to_account_id,
        transfer.amount,
        transfer.idempotency_key
      )

    if Signing.valid?(message, sig, public_key),
      do: {:ok, :signature},
      else: {:error, :invalid_signature}
  end

  # The sum runs under the sender's row lock, so two payments by the same
  # agent cannot both fit under the limit by checking at the same moment.
  defp authorize(repo, %Account{id: id}, _to, transfer, {:agent, %ApiKey{account_id: id} = key}) do
    spent = repo.one(spent_today_query(key.id))

    if spent + transfer.amount <= key.daily_limit,
      do: {:ok, :agent},
      else: {:error, :daily_limit_exceeded}
  end

  # An agent paying over Lightning: from its own account to the lightning
  # account, within the separate Lightning limit its owner signed. As above,
  # the sum runs under the row locks (here the lightning account's too), so
  # two payments cannot both squeeze under the limit at once.
  defp authorize(
         repo,
         %Account{id: id},
         %Account{kind: "lightning"},
         transfer,
         {:lightning, %ApiKey{account_id: id} = key}
       ) do
    case key.lightning_daily_limit do
      nil ->
        {:error, :lightning_not_allowed}

      limit ->
        if lightning_spent(repo, key.id) + transfer.amount <= limit,
          do: {:ok, :lightning},
          else: {:error, :lightning_daily_limit_exceeded}
    end
  end

  # Sats coming back from a Lightning payment go only to the key's own account.
  # No limit applies: a refund only ever gives back what was debited.
  defp authorize(
         _repo,
         %Account{kind: "lightning"},
         %Account{id: id},
         _transfer,
         {:lightning_refund, %ApiKey{account_id: id}}
       ),
       do: {:ok, :lightning_refund}

  defp authorize(_repo, _from, _to, _transfer, {:signature, _sig}),
    do: {:error, :invalid_signature}

  defp authorize(_repo, _from, _to, _transfer, _authorization), do: {:error, :forbidden}

  # A person, or their agent, pays only their friends. A deposit (from the
  # external account, by an admin) can go to anyone, and a Lightning payment
  # or refund moves sats to or from the lightning account, which is nobody's
  # friend.
  defp check_friends(_repo, how, _from_id, _to_id)
       when how in [:deposit, :lightning, :lightning_refund],
       do: {:ok, how}

  defp check_friends(repo, _how, from_id, to_id) do
    if repo.exists?(Friends.friendship_query(from_id, to_id)),
      do: {:ok, :friends},
      else: {:error, :not_a_friend}
  end

  # The external and lightning accounts stand for the outside world and may
  # go negative; a user account may not. This runs after the lock, so no
  # concurrent transfer can spend the same sats between this check and the
  # insert.
  defp check_funds(_repo, %Account{kind: kind}, _amount) when kind in ["external", "lightning"],
    do: {:ok, kind}

  defp check_funds(repo, %Account{id: id}, amount) do
    balance = repo.one(balance_query(id))

    if balance >= amount, do: {:ok, balance}, else: {:error, :insufficient_funds}
  end

  # `incoming` is this request's transfer, validated but not inserted. Both
  # replay clauses below compare it with the stored transfer through replay/2.
  defp handle_result({:ok, %{transfer: transfer}}, _incoming), do: {:ok, transfer}

  # Replay path 1: the key was found under the lock (check_replay/2). This is
  # the usual retry: same accounts, so it waited for the first request.
  defp handle_result({:error, :replay, {:replayed, existing}, _}, incoming),
    do: replay(existing, incoming)

  defp handle_result({:error, :transfer, %Ecto.Changeset{} = changeset, _}, incoming) do
    # Replay path 2: two requests with the same key but different accounts do
    # not wait on each other's locks, so both can pass check_replay/2 and race
    # to insert. The unique index lets exactly one win; the loser lands here
    # after its transaction has rolled back (nothing of it was written).
    #
    # Different accounts under one key is exactly the mismatch replay/2
    # rejects, so this path needs the comparison as much as path 1 does:
    # without it the loser would silently get the winner's transfer back.
    if idempotency_key_taken?(changeset) do
      Transfer
      |> Repo.get_by!(idempotency_key: incoming.idempotency_key)
      |> replay(incoming)
    else
      {:error, changeset}
    end
  end

  defp handle_result({:error, _step, reason, _changes}, _incoming), do: {:error, reason}

  # A key may only be reused for the SAME request. The first clause matches
  # when both transfers have the same sender, receiver and amount: a variable
  # that appears twice in one pattern (`from`, `to`, `amount` here) must be
  # bound to equal values on both sides, or the clause does not match. Then
  # this is a client retry, and the stored transfer is returned. Anything else
  # is a different request under a key already used: answering with the
  # stored transfer would tell the client its new request succeeded when
  # nothing was paid, so it is a conflict instead.
  defp replay(
         %Transfer{from_account_id: from, to_account_id: to, amount: amount} = existing,
         %Transfer{from_account_id: from, to_account_id: to, amount: amount}
       ),
       do: {:ok, %{existing | replayed: true}}

  defp replay(_existing, _incoming), do: {:error, :idempotency_conflict}

  defp idempotency_key_taken?(changeset) do
    Enum.any?(changeset.errors, fn {field, {_msg, opts}} ->
      field == :idempotency_key and opts[:constraint] == :unique
    end)
  end

  @doc """
  Sats an agent key has sent since midnight UTC, which its daily limit counts.
  Lightning payments and refunds are left out: they have their own limit
  (`lightning_spent_today/1`).
  """
  @spec spent_today(integer()) :: integer()
  def spent_today(api_key_id), do: Repo.one(spent_today_query(api_key_id))

  defp spent_today_query(api_key_id) do
    today = start_of_today()
    lightning_ids = from a in Account, where: a.kind == "lightning", select: a.id

    from t in Transfer,
      where: t.api_key_id == ^api_key_id and t.inserted_at >= ^today,
      where: t.from_account_id not in subquery(lightning_ids),
      where: t.to_account_id not in subquery(lightning_ids),
      select: type(coalesce(sum(t.amount), 0), :integer)
  end

  @doc """
  Sats an agent key has paid over Lightning since midnight UTC, which its
  Lightning daily limit counts: today's payments minus today's refunds.

  Never below 0: a refund today for a payment made yesterday gives back
  yesterday's limit, not extra room today.
  """
  @spec lightning_spent_today(integer()) :: integer()
  def lightning_spent_today(api_key_id), do: lightning_spent(Repo, api_key_id)

  # Takes `repo` so authorize/5 can run it inside the transfer's transaction.
  defp lightning_spent(repo, api_key_id) do
    today = start_of_today()

    # Each of the key's transfers touching the lightning account is either a
    # payment (sats TO it, counted +) or a refund (sats FROM it, counted -).
    net =
      repo.one(
        from t in Transfer,
          join: ln in Account,
          on: ln.kind == "lightning" and (t.to_account_id == ln.id or t.from_account_id == ln.id),
          where: t.api_key_id == ^api_key_id and t.inserted_at >= ^today,
          select:
            type(
              coalesce(
                sum(
                  fragment(
                    "CASE WHEN ? = ? THEN ? ELSE -? END",
                    t.to_account_id,
                    ln.id,
                    t.amount,
                    t.amount
                  )
                ),
                0
              ),
              :integer
            )
      )

    max(net, 0)
  end

  # Midnight UTC today: when both daily limits start over.
  defp start_of_today, do: DateTime.new!(Date.utc_today(), ~T[00:00:00], "Etc/UTC")

  defp balance_query(account_id) do
    # SUM over a bigint column comes back from Postgres as numeric (a Decimal
    # in Elixir); type/2 casts it back to an integer in the query itself.
    from e in Entry,
      where: e.account_id == ^account_id,
      select: type(coalesce(sum(e.amount), 0), :integer)
  end
end
