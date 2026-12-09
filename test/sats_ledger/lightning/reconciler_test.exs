defmodule SatsLedger.Lightning.ReconcilerTest do
  # FakeNode is registered under one global name, so these tests run one at a time.
  use SatsLedger.DataCase, async: false

  import ExUnit.CaptureLog
  import SatsLedger.LedgerFixtures

  alias SatsLedger.{FakeNode, Ledger, Lightning}
  alias SatsLedger.Lightning.{Payment, Reconciler}

  setup do
    external = external_account_fixture()
    ln = lightning_account_fixture()
    agent_account = account_fixture(%{name: "agent owner"})
    fund(external, agent_account, 10_000)
    key = lightning_key_fixture(agent_account, 5_000)

    %{a: agent_account, ln: ln, key: key}
  end

  defp payment_attrs do
    %{
      idempotency_key: unique_key(),
      url: "http://seller.test/btc",
      macaroon: "AgEEbHNhdAJCAAA",
      payment_request: "lnbcrt10u1#{System.unique_integer([:positive])}",
      payment_hash: Base.encode16(:crypto.strong_rand_bytes(32), case: :lower),
      amount_sat: 1_000,
      fee_budget_sat: 10
    }
  end

  # A pending payment of 1_000 sats with a 10 sat fee budget (1_010 debited),
  # last touched `seconds_ago`.
  defp pending_payment(key, seconds_ago \\ 120) do
    {:ok, p} = Lightning.reserve(key, payment_attrs())
    touched_at(p, seconds_ago)
  end

  defp touched_at(p, seconds_ago) do
    at = DateTime.add(DateTime.utc_now(:second), -seconds_ago, :second)
    p |> Ecto.Changeset.change(updated_at: at) |> Repo.update!()
  end

  # After every test: the ledger still sums to 0, and the lightning account
  # holds what succeeded payments sent out (amount + rounded fee) plus the
  # full debit of each payment still pending.
  defp assert_books_balanced(ln) do
    assert Ledger.entries_total() == 0

    paid_out = sum_where("succeeded", &(&1.amount_sat + &1.fee_sat))
    still_held = sum_where("pending", &(&1.amount_sat + &1.fee_budget_sat))
    assert Ledger.balance(ln.id) == paid_out + still_held
  end

  defp sum_where(status, amount) do
    from(p in Payment, where: p.status == ^status) |> Repo.all() |> Enum.map(amount) |> Enum.sum()
  end

  test "a pending payment the node says succeeded is settled with its fee refund", %{
    a: a,
    ln: ln,
    key: key
  } do
    p = pending_payment(key)
    FakeNode.start(track: %{p.payment_hash => {:succeeded, %{preimage: "cafe", fee_msat: 1_500}}})

    assert Reconciler.run_once() == :ok

    assert %Payment{status: "succeeded", preimage: "cafe", fee_sat: 2} = Repo.get!(Payment, p.id)
    # 1_010 debited, 8 of the fee budget refunded.
    assert Ledger.balance(a.id) == 10_000 - 1_002
    assert_books_balanced(ln)
  end

  test "a pending payment the node never started is refunded and failed", %{
    a: a,
    ln: ln,
    key: key
  } do
    # The other half of "LND unreachable when paying": the row stayed pending,
    # and the node has no record of the hash.
    p = pending_payment(key)
    FakeNode.start(track: %{p.payment_hash => {:error, :not_found}})

    assert Reconciler.run_once() == :ok

    assert %Payment{status: "failed"} = Repo.get!(Payment, p.id)
    assert Ledger.balance(a.id) == 10_000
    assert_books_balanced(ln)
  end

  test "a pending payment the node cannot answer for is left as it is", %{
    a: a,
    ln: ln,
    key: key
  } do
    p = pending_payment(key)
    FakeNode.start(track: %{p.payment_hash => {:error, :unreachable}})

    log = capture_log(fn -> assert Reconciler.run_once() == :ok end)

    assert log =~ p.payment_hash
    assert %Payment{status: "pending"} = Repo.get!(Payment, p.id)
    assert Ledger.balance(a.id) == 10_000 - 1_010
    assert_books_balanced(ln)
  end

  test "a payment still in flight is left pending", %{key: key} do
    p = pending_payment(key)
    FakeNode.start(track: %{p.payment_hash => :in_flight})

    assert Reconciler.run_once() == :ok
    assert %Payment{status: "pending"} = Repo.get!(Payment, p.id)
  end

  test "a reservation that never reached the node is failed without asking it", %{
    a: a,
    ln: ln,
    key: key
  } do
    # What a crash between inserting the row and debiting leaves behind.
    p =
      %Payment{api_key_id: key.id}
      |> Payment.changeset(payment_attrs())
      |> Repo.insert!()
      |> touched_at(120)

    # A track answer the reconciler must not use: a reserving row was never paid.
    FakeNode.start(track: %{p.payment_hash => {:succeeded, %{preimage: "cafe", fee_msat: 0}}})

    assert Reconciler.run_once() == :ok

    assert %Payment{status: "failed", refund_transfer_id: nil} = Repo.get!(Payment, p.id)
    assert Ledger.balance(a.id) == 10_000
    assert_books_balanced(ln)
  end

  test "a payment touched 10 seconds ago is skipped", %{a: a, ln: ln, key: key} do
    p = pending_payment(key, 10)
    FakeNode.start(track: %{p.payment_hash => {:error, :not_found}})

    assert Reconciler.run_once() == :ok

    assert %Payment{status: "pending"} = Repo.get!(Payment, p.id)
    assert Ledger.balance(a.id) == 10_000 - 1_010
    assert_books_balanced(ln)
  end
end
