defmodule SatsLedger.LightningTest do
  use SatsLedger.DataCase, async: true

  import SatsLedger.LedgerFixtures

  alias SatsLedger.{Ledger, Lightning}
  alias SatsLedger.Lightning.Payment

  setup do
    external = external_account_fixture()
    ln = lightning_account_fixture()
    agent_account = account_fixture(%{name: "agent owner"})
    fund(external, agent_account, 10_000)
    key = lightning_key_fixture(agent_account, 5_000)

    %{a: agent_account, ln: ln, key: key}
  end

  defp attrs(overrides \\ %{}) do
    Enum.into(overrides, %{
      idempotency_key: unique_key(),
      url: "http://seller.test/btc",
      macaroon: "AgEEbHNhdAJCAAA",
      payment_request: "lnbcrt10u1#{System.unique_integer([:positive])}",
      payment_hash: Base.encode16(:crypto.strong_rand_bytes(32), case: :lower),
      amount_sat: 1_000,
      fee_budget_sat: 10
    })
  end

  # After every test: the ledger still sums to 0, and the lightning account
  # holds exactly what succeeded payments sent out (amount + rounded fee).
  defp assert_books_balanced(ln) do
    assert Ledger.entries_total() == 0

    paid_out =
      Repo.one(
        from p in Payment,
          where: p.status == "succeeded",
          select: type(coalesce(sum(p.amount_sat + p.fee_sat), 0), :integer)
      )

    assert Ledger.balance(ln.id) == paid_out
  end

  describe "reserve/2" do
    test "debits amount + fee budget and leaves the payment pending", %{a: a, ln: ln, key: key} do
      assert {:ok, %Payment{status: "pending"} = p} = Lightning.reserve(key, attrs())
      assert p.api_key_id == key.id
      assert is_integer(p.debit_transfer_id)
      assert Ledger.balance(a.id) == 10_000 - 1_010
      assert Ledger.balance(ln.id) == 1_010
      assert Ledger.lightning_spent_today(key.id) == 1_010
    end

    test "over the Lightning limit: refused, row failed, nothing debited", %{
      a: a,
      ln: ln,
      key: key
    } do
      a_attrs = attrs(%{amount_sat: 4_995, fee_budget_sat: 50})

      assert {:error, :lightning_daily_limit_exceeded} = Lightning.reserve(key, a_attrs)

      assert %Payment{status: "failed", failure_reason: "lightning_daily_limit_exceeded"} =
               Lightning.get(key.id, a_attrs.idempotency_key)

      assert Ledger.balance(a.id) == 10_000
      assert_books_balanced(ln)
    end

    test "a key without a Lightning grant is refused before any debit", %{
      a: a,
      ln: ln,
      key: key
    } do
      key = %{key | lightning_daily_limit: nil}
      assert {:error, :lightning_not_allowed} = Lightning.reserve(key, attrs())
      assert Ledger.balance(a.id) == 10_000
      assert_books_balanced(ln)
    end

    test "the same idempotency key twice debits once", %{a: a, ln: ln, key: key} do
      a_attrs = attrs()
      assert {:ok, first} = Lightning.reserve(key, a_attrs)
      assert {:existing, again} = Lightning.reserve(key, a_attrs)
      assert again.id == first.id
      assert Ledger.balance(a.id) == 10_000 - 1_010
      assert Ledger.balance(ln.id) == 1_010
    end

    test "the same idempotency key for another URL is a conflict", %{a: a, key: key} do
      a_attrs = attrs()
      assert {:ok, _} = Lightning.reserve(key, a_attrs)

      assert {:error, :idempotency_conflict} =
               Lightning.reserve(key, %{
                 a_attrs
                 | url: "http://seller.test/other",
                   payment_hash: Base.encode16(:crypto.strong_rand_bytes(32), case: :lower)
               })

      assert Ledger.balance(a.id) == 10_000 - 1_010
    end

    test "the same invoice under another key is refused", %{a: a, key: key} do
      other_key = lightning_key_fixture(a, 5_000)
      a_attrs = attrs()
      assert {:ok, _} = Lightning.reserve(key, a_attrs)

      assert {:error, :payment_hash_taken} =
               Lightning.reserve(other_key, %{a_attrs | idempotency_key: unique_key()})

      assert Ledger.balance(a.id) == 10_000 - 1_010
    end

    test "invalid attrs write nothing", %{key: key} do
      assert {:error, %Ecto.Changeset{}} = Lightning.reserve(key, attrs(%{amount_sat: 0}))
      assert Repo.aggregate(Payment, :count) == 0
    end
  end

  describe "settle/2" do
    test "success keeps the rounded-up fee and refunds the rest of the budget", %{
      a: a,
      ln: ln,
      key: key
    } do
      {:ok, p} = Lightning.reserve(key, attrs())
      before = Ledger.lightning_spent_today(key.id)
      Lightning.subscribe()

      assert {:ok, settled} =
               Lightning.settle(p, {:succeeded, %{preimage: "cafe", fee_msat: 1_500}})

      assert %Payment{status: "succeeded", preimage: "cafe", fee_msat: 1_500, fee_sat: 2} =
               settled

      assert is_integer(settled.refund_transfer_id)
      assert Ledger.balance(a.id) == 10_000 - 1_002
      assert Ledger.lightning_spent_today(key.id) == before - 8
      assert_received {:lightning_payment, %Payment{id: id, status: "succeeded"}}
      assert id == p.id
      assert_books_balanced(ln)
    end

    test "a fee that uses the whole budget refunds nothing", %{ln: ln, key: key} do
      {:ok, p} = Lightning.reserve(key, attrs())

      assert {:ok, %Payment{status: "succeeded", fee_sat: 10, refund_transfer_id: nil}} =
               Lightning.settle(p, {:succeeded, %{preimage: "cafe", fee_msat: 10_000}})

      assert_books_balanced(ln)
    end

    test "failure refunds everything", %{a: a, ln: ln, key: key} do
      {:ok, p} = Lightning.reserve(key, attrs())

      assert {:ok, %Payment{status: "failed", failure_reason: "FAILURE_REASON_NO_ROUTE"}} =
               Lightning.settle(p, {:failed, "FAILURE_REASON_NO_ROUTE"})

      assert Ledger.balance(a.id) == 10_000
      assert Ledger.lightning_spent_today(key.id) == 0
      assert_books_balanced(ln)
    end

    test "settling twice changes nothing", %{a: a, ln: ln, key: key} do
      {:ok, p} = Lightning.reserve(key, attrs())
      {:ok, first} = Lightning.settle(p, {:succeeded, %{preimage: "cafe", fee_msat: 1_500}})

      assert {:ok, ^first} =
               Lightning.settle(p, {:succeeded, %{preimage: "cafe", fee_msat: 1_500}})

      # A different answer after a final one is ignored too.
      assert {:ok, ^first} = Lightning.settle(p, {:failed, "late"})
      assert Ledger.balance(a.id) == 10_000 - 1_002
      assert_books_balanced(ln)
    end

    test "in flight leaves the payment pending", %{a: a, key: key} do
      {:ok, p} = Lightning.reserve(key, attrs())
      assert {:ok, %Payment{status: "pending"}} = Lightning.settle(p, :in_flight)
      assert Ledger.balance(a.id) == 10_000 - 1_010
    end

    test "a reservation that never reached its debit fails without a refund", %{
      a: a,
      ln: ln,
      key: key
    } do
      # What a crash between inserting the row and debiting leaves behind.
      p = Repo.insert!(Payment.changeset(%Payment{api_key_id: key.id}, attrs()))

      assert {:ok, %Payment{status: "failed", refund_transfer_id: nil}} =
               Lightning.settle(p, :never_paid)

      assert Ledger.balance(a.id) == 10_000
      assert_books_balanced(ln)
    end

    test "a reservation debited but never marked pending is refunded", %{
      a: a,
      ln: ln,
      key: key
    } do
      {:ok, p} = Lightning.reserve(key, attrs())
      # As if we crashed after the debit committed, before the row said so.
      p =
        p |> Ecto.Changeset.change(status: "reserving", debit_transfer_id: nil) |> Repo.update!()

      assert {:ok, %Payment{status: "failed"}} = Lightning.settle(p, :never_paid)
      assert Ledger.balance(a.id) == 10_000
      assert_books_balanced(ln)
    end
  end

  describe "lookups" do
    test "get/2, recent/1 and doubtful/1", %{key: key} do
      {:ok, old} = Lightning.reserve(key, attrs())
      {:ok, fresh} = Lightning.reserve(key, attrs())
      {:ok, done} = Lightning.reserve(key, attrs())
      {:ok, _} = Lightning.settle(done, {:failed, "no route"})

      two_minutes_ago = DateTime.add(DateTime.utc_now(:second), -120, :second)

      Repo.update_all(from(p in Payment, where: p.id in ^[old.id, done.id]),
        set: [updated_at: two_minutes_ago]
      )

      assert Lightning.get(key.id, fresh.idempotency_key).id == fresh.id
      assert Lightning.get(key.id, "nope") == nil
      assert Enum.map(Lightning.recent(2), & &1.id) == [done.id, fresh.id]
      assert Enum.map(Lightning.doubtful(60), & &1.id) == [old.id]
    end
  end
end
