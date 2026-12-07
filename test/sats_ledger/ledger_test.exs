defmodule SatsLedger.LedgerTest do
  use SatsLedger.DataCase, async: true

  import SatsLedger.LedgerFixtures

  alias SatsLedger.Ledger
  alias SatsLedger.Ledger.{Entry, Transfer}

  setup do
    external = external_account_fixture()
    alice = account_fixture(%{name: "alice"})
    bob = account_fixture(%{name: "bob"})
    fund(external, alice, 1_000)

    %{external: external, alice: alice, bob: bob}
  end

  # How many rows the ledger holds right now. A rejected transfer must leave
  # this exactly as it was.
  defp row_counts, do: {Repo.aggregate(Entry, :count), Repo.aggregate(Transfer, :count)}

  describe "transfer/2" do
    test "moves sats with one debit and one credit entry", %{alice: alice, bob: bob} do
      assert {:ok, %Transfer{replayed: false} = transfer} =
               Ledger.transfer(%{from_id: alice.id, to_id: bob.id, amount: 300}, "k1")

      assert Ledger.balance(alice.id) == 700
      assert Ledger.balance(bob.id) == 300

      amounts =
        Repo.all(from e in Entry, where: e.transfer_id == ^transfer.id, select: e.amount)

      assert Enum.sort(amounts) == [-300, 300]
    end

    test "a replayed key returns the same transfer and writes nothing", %{
      alice: alice,
      bob: bob
    } do
      attrs = %{from_id: alice.id, to_id: bob.id, amount: 1_000}
      assert {:ok, first} = Ledger.transfer(attrs, "retry-me")
      entry_count = Repo.aggregate(Entry, :count)

      # Alice has nothing left, so a replay must not reach the funds check.
      assert {:ok, %Transfer{replayed: true} = again} = Ledger.transfer(attrs, "retry-me")
      assert again.id == first.id
      assert Repo.aggregate(Entry, :count) == entry_count
      assert Ledger.balance(alice.id) == 0
      assert Ledger.balance(bob.id) == 1_000
    end

    test "rejects a transfer larger than the sender's balance", %{alice: alice, bob: bob} do
      before = row_counts()

      assert {:error, :insufficient_funds} =
               Ledger.transfer(%{from_id: alice.id, to_id: bob.id, amount: 1_001}, "k1")

      assert Ledger.balance(alice.id) == 1_000
      refute Repo.get_by(Transfer, idempotency_key: "k1")
      assert row_counts() == before
    end

    test "rejects a transfer to the same account", %{alice: alice} do
      before = row_counts()

      assert {:error, :same_account} =
               Ledger.transfer(%{from_id: alice.id, to_id: alice.id, amount: 1}, "k1")

      assert row_counts() == before
    end

    test "rejects an unknown account", %{alice: alice} do
      before = row_counts()

      assert {:error, :not_found} =
               Ledger.transfer(%{from_id: alice.id, to_id: -1, amount: 1}, "k1")

      assert {:error, :not_found} =
               Ledger.transfer(%{from_id: -1, to_id: alice.id, amount: 1}, "k2")

      assert row_counts() == before
    end

    test "the external account can go negative", %{external: external, bob: bob} do
      assert {:ok, _} = Ledger.transfer(%{from_id: external.id, to_id: bob.id, amount: 50}, "k1")
      assert Ledger.balance(external.id) == -1_050
      assert Repo.one(from e in Entry, select: sum(e.amount)) == Decimal.new(0)
    end
  end

  describe "transfer/2 with a bad amount" do
    for {name, amount} <- [zero: 0, negative: -5, float: 1.5, nil: nil, text: "abc"] do
      test "rejects #{name} amount and writes nothing", %{alice: alice, bob: bob} do
        before = row_counts()

        assert {:error, %Ecto.Changeset{} = changeset} =
                 Ledger.transfer(
                   %{from_id: alice.id, to_id: bob.id, amount: unquote(amount)},
                   "bad"
                 )

        assert Keyword.has_key?(changeset.errors, :amount)
        assert row_counts() == before
        assert Ledger.balance(alice.id) == 1_000
        assert Ledger.balance(bob.id) == 0
      end
    end

    # The database also has a check constraint that rejects these, which would
    # still produce an error on :amount. Asserting the message proves the
    # changeset itself caught the amount before anything reached the database.
    for {name, amount} <- [zero: 0, negative: -5] do
      test "the changeset, not the database, rejects #{name} amount", %{alice: alice, bob: bob} do
        assert {:error, %Ecto.Changeset{} = changeset} =
                 Ledger.transfer(
                   %{from_id: alice.id, to_id: bob.id, amount: unquote(amount)},
                   "bad"
                 )

        assert {"must be greater than %{number}", _} = changeset.errors[:amount]
      end
    end

    test "a missing amount key is rejected like a nil amount", %{alice: alice, bob: bob} do
      before = row_counts()

      assert {:error, %Ecto.Changeset{} = changeset} =
               Ledger.transfer(%{from_id: alice.id, to_id: bob.id}, "bad")

      assert Keyword.has_key?(changeset.errors, :amount)
      assert row_counts() == before
    end

    # Documents actual behaviour: Ecto casts a numeric string to an integer, so
    # "100" is accepted as 100 sats rather than rejected.
    test "a numeric string amount is cast to an integer and accepted", %{
      alice: alice,
      bob: bob
    } do
      assert {:ok, %Transfer{amount: 100}} =
               Ledger.transfer(%{from_id: alice.id, to_id: bob.id, amount: "100"}, "k1")

      assert Ledger.balance(bob.id) == 100
    end
  end
end
