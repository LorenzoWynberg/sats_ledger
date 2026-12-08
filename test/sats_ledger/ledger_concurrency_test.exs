defmodule SatsLedger.LedgerConcurrencyTest do
  # Every other database test runs inside the SQL sandbox: one connection per
  # test, wrapped in a transaction that is rolled back at the end. That makes
  # real concurrency impossible: in shared mode every process's queries use
  # that one connection, and otherwise a spawned process has none.
  #
  # This test needs transfers racing on separate connections, so it runs
  # outside the sandbox with Sandbox.unboxed_run/2. Its rows are really
  # committed, so it deletes them itself in on_exit, and it is async: false so
  # no sandboxed test is running while they exist.
  use ExUnit.Case, async: false

  import Ecto.Query
  import SatsLedger.LedgerFixtures

  alias Ecto.Adapters.SQL.Sandbox
  alias SatsLedger.{Ledger, Repo}
  alias SatsLedger.Ledger.{Account, Entry, Transfer}

  @transfers 50

  setup do
    {external, users} =
      unboxed(fn ->
        users = for name <- ~w(alice bob carol dave), do: account_fixture(%{name: name})
        make_friends(users)
        {external_account_fixture(), users}
      end)

    account_ids = [external.id | Enum.map(users, & &1.id)]
    on_exit(fn -> unboxed(fn -> delete_rows(account_ids) end) end)

    %{external: external, users: users, account_ids: account_ids}
  end

  test "#{@transfers} concurrent transfers keep the books balanced", %{
    external: external,
    users: [alice, bob, carol | _] = users,
    account_ids: account_ids
  } do
    for user <- [alice, bob] do
      assert {:ok, _} = transfer(external, user, 1_000, "fund-#{user.id}")
    end

    # Alice and Bob pay each other in both directions at once, and both also
    # pay Carol, who never pays back. Together they ask to send far more than
    # the 2_000 sats they hold, so without the row locks two transfers would
    # read the same balance, both pass the funds check, and overdraw.
    routes = [{alice, bob}, {bob, alice}, {alice, carol}, {bob, carol}]

    results =
      1..@transfers
      |> Task.async_stream(
        fn i ->
          {from, to} = Enum.at(routes, rem(i, length(routes)))
          transfer(from, to, 200 + rem(i * 37, 400), "race-#{alice.id}-#{i}")
        end,
        # As many at once as there are connections in the pool: more would
        # only queue for a connection, not for the row locks under test.
        max_concurrency: Repo.config()[:pool_size],
        timeout: :infinity
      )
      |> Enum.map(fn {:ok, result} -> result end)

    successes = Enum.count(results, &match?({:ok, _}, &1))
    assert successes > 0
    assert Enum.all?(results, &(match?({:ok, _}, &1) or &1 == {:error, :insufficient_funds}))

    unboxed(fn ->
      entries = from(e in Entry, where: e.account_id in ^account_ids)

      assert Repo.one(select(entries, [e], type(sum(e.amount), :integer))) == 0

      for user <- users do
        balance = Ledger.balance(user.id)
        assert balance >= 0, "#{user.name} is overdrawn: balance #{balance}"
      end

      # Two funding transfers plus every successful race transfer, two entries each.
      assert Repo.aggregate(entries, :count) == 2 * (2 + successes)
    end)
  end

  test "requests racing with one idempotency key create one transfer", %{
    external: external,
    users: [alice, bob, carol, dave]
  } do
    for user <- [alice, carol] do
      assert {:ok, _} = transfer(external, user, 1_000, "fund-#{user.id}")
    end

    # Half the requests use different accounts, so they do not wait on each
    # other's row locks and only the unique index can stop a second payment.
    # Reusing a key for a different request is a conflict, so exactly one
    # request pays: the rest replay it (same route as the winner) or get
    # :idempotency_conflict (the other route). Both replay paths run here: a
    # same-route loser usually finds the key under the lock, an other-route
    # loser usually loses the race on the unique index.
    key = "same-key-#{alice.id}"

    results =
      1..10
      |> Task.async_stream(
        fn i ->
          {from, to} = if rem(i, 2) == 0, do: {alice, bob}, else: {carol, dave}
          transfer(from, to, 100, key)
        end,
        max_concurrency: 10,
        timeout: :infinity
      )
      |> Enum.map(fn {:ok, result} -> result end)

    {oks, conflicts} = Enum.split_with(results, &match?({:ok, _}, &1))
    assert Enum.all?(conflicts, &(&1 == {:error, :idempotency_conflict}))

    # One request created the transfer; every other {:ok, _} is a replay of it.
    assert [id] = oks |> Enum.map(fn {:ok, transfer} -> transfer.id end) |> Enum.uniq()
    assert Enum.count(oks, fn {:ok, transfer} -> not transfer.replayed end) == 1

    # The winner's route had 5 requests and the other route 5: the winner's 4
    # siblings replay it and all 5 of the other route conflict.
    assert {length(oks), length(conflicts)} == {5, 5}

    unboxed(fn ->
      assert Repo.aggregate(from(t in Transfer, where: t.idempotency_key == ^key), :count) == 1
      assert Repo.aggregate(from(e in Entry, where: e.transfer_id == ^id), :count) == 2

      paid = Ledger.balance(bob.id) + Ledger.balance(dave.id)
      assert paid == 100
    end)
  end

  # Runs fun on a connection of its own, outside the sandbox.
  defp unboxed(fun), do: Sandbox.unboxed_run(Repo, fun)

  # Signed by the sender (or a deposit), the way a wallet would send it.
  defp transfer(from, to, amount, key) do
    attrs = %{from_id: from.id, to_id: to.id, amount: amount}
    unboxed(fn -> transfer(attrs, key) end)
  end

  defp delete_rows(account_ids) do
    transfers =
      from t in Transfer,
        where: t.from_account_id in ^account_ids or t.to_account_id in ^account_ids

    Repo.delete_all(
      from e in Entry, where: e.transfer_id in subquery(select(transfers, [t], t.id))
    )

    Repo.delete_all(transfers)
    Repo.delete_all(from a in Account, where: a.id in ^account_ids)
  end
end
