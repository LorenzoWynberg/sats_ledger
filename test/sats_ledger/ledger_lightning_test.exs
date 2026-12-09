defmodule SatsLedger.LedgerLightningTest do
  use SatsLedger.DataCase, async: true

  import SatsLedger.LedgerFixtures

  alias SatsLedger.Ledger

  setup do
    external = external_account_fixture()
    ln = lightning_account_fixture()
    agent_account = account_fixture(%{name: "agent owner"})
    friend = account_fixture(%{name: "friend"})
    fund(external, agent_account, 1_000)

    # Task 2 adds the signed Lightning grant; until then a key gets its
    # Lightning limit set directly. No friendship with anyone on purpose.
    {_token, key} = agent_key_fixture(agent_account)
    key = key |> Ecto.Changeset.change(lightning_daily_limit: 500) |> Repo.update!()

    %{a: agent_account, ln: ln, friend: friend, key: key}
  end

  defp pay(a, ln, amount, key, idempotency_key) do
    Ledger.transfer(
      %{from_id: a.id, to_id: ln.id, amount: amount},
      idempotency_key,
      {:lightning, key}
    )
  end

  defp refund(a, ln, amount, key, idempotency_key) do
    Ledger.transfer(
      %{from_id: ln.id, to_id: a.id, amount: amount},
      idempotency_key,
      {:lightning_refund, key}
    )
  end

  test "lightning_account!/0 finds the lightning account", %{ln: ln} do
    assert Ledger.lightning_account!().id == ln.id
  end

  test "a Lightning debit moves sats to the lightning account and skips the friends check", %{
    a: a,
    ln: ln,
    key: key
  } do
    assert {:ok, t} = pay(a, ln, 300, key, "ln:h1")
    assert t.api_key_id == key.id
    assert Ledger.balance(a.id) == 700
    assert Ledger.balance(ln.id) == 300
  end

  test "a refund moves sats back to the key's account, tagged with the key", %{
    a: a,
    ln: ln,
    key: key
  } do
    {:ok, _} = pay(a, ln, 300, key, "ln:h1")

    assert {:ok, t} = refund(a, ln, 100, key, "ln:h1:refund")
    assert t.api_key_id == key.id
    assert Ledger.balance(a.id) == 800
    assert Ledger.balance(ln.id) == 200
  end

  test "a key without a Lightning grant is refused", %{a: a, ln: ln, key: key} do
    assert {:error, :lightning_not_allowed} =
             pay(a, ln, 1, %{key | lightning_daily_limit: nil}, "ln:h1")

    assert Ledger.balance(a.id) == 1_000
  end

  test "the Lightning limit counts debits minus refunds", %{a: a, ln: ln, key: key} do
    {:ok, _} = pay(a, ln, 300, key, "ln:h1")
    {:ok, _} = refund(a, ln, 100, key, "ln:h1:refund")
    assert Ledger.lightning_spent_today(key.id) == 200

    # 200 + 301 is over the 500 limit; 200 + 300 is exactly at it.
    assert {:error, :lightning_daily_limit_exceeded} = pay(a, ln, 301, key, "ln:h2")
    assert {:ok, _} = pay(a, ln, 300, key, "ln:h3")
    assert Ledger.lightning_spent_today(key.id) == 500

    # At the limit nothing more passes, until another refund makes room.
    assert {:error, :lightning_daily_limit_exceeded} = pay(a, ln, 300, key, "ln:h4")
    {:ok, _} = refund(a, ln, 300, key, "ln:h3:refund")
    assert {:ok, _} = pay(a, ln, 300, key, "ln:h4")
  end

  test "Lightning spending does not use up the send limit", %{a: a, ln: ln, key: key} do
    {:ok, _} = pay(a, ln, 300, key, "ln:h1")
    {:ok, _} = refund(a, ln, 100, key, "ln:h1:refund")

    assert Ledger.spent_today(key.id) == 0
  end

  test "{:lightning, key} to a non-lightning account is forbidden", %{
    a: a,
    friend: friend,
    key: key
  } do
    make_friends([a, friend])

    assert {:error, :forbidden} =
             Ledger.transfer(
               %{from_id: a.id, to_id: friend.id, amount: 1},
               "x",
               {:lightning, key}
             )
  end

  test "{:lightning_refund, key} to another account is forbidden", %{
    a: a,
    ln: ln,
    friend: friend,
    key: key
  } do
    {:ok, _} = pay(a, ln, 300, key, "ln:h1")

    assert {:error, :forbidden} =
             Ledger.transfer(
               %{from_id: ln.id, to_id: friend.id, amount: 1},
               "y",
               {:lightning_refund, key}
             )
  end

  test "all entries still sum to 0", %{a: a, ln: ln, key: key} do
    {:ok, _} = pay(a, ln, 300, key, "ln:h1")
    {:ok, _} = refund(a, ln, 300, key, "ln:h1:refund")
    {:ok, _} = pay(a, ln, 50, key, "ln:h2")

    assert Ledger.entries_total() == 0
  end
end
