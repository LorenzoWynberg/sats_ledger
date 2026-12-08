defmodule SatsLedger.LedgerTest do
  use SatsLedger.DataCase, async: true

  import SatsLedger.LedgerFixtures

  alias SatsLedger.Ledger
  alias SatsLedger.Ledger.{Entry, Transfer}

  setup do
    external = external_account_fixture()
    alice = account_fixture(%{name: "alice"})
    bob = account_fixture(%{name: "bob"})
    make_friends([alice, bob])
    fund(external, alice, 1_000)

    %{external: external, alice: alice, bob: bob}
  end

  # How many rows the ledger holds right now. A rejected transfer must leave
  # this exactly as it was.
  defp row_counts, do: {Repo.aggregate(Entry, :count), Repo.aggregate(Transfer, :count)}

  describe "transfer/2" do
    test "moves sats with one debit and one credit entry", %{alice: alice, bob: bob} do
      assert {:ok, %Transfer{replayed: false} = transfer} =
               transfer(%{from_id: alice.id, to_id: bob.id, amount: 300}, "k1")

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
      assert {:ok, first} = transfer(attrs, "retry-me")
      entry_count = Repo.aggregate(Entry, :count)

      # Alice has nothing left, so a replay must not reach the funds check.
      assert {:ok, %Transfer{replayed: true} = again} = transfer(attrs, "retry-me")
      assert again.id == first.id
      assert Repo.aggregate(Entry, :count) == entry_count
      assert Ledger.balance(alice.id) == 0
      assert Ledger.balance(bob.id) == 1_000
    end

    # A key already used for one request must not be reused for another. Each
    # test changes one field of the first request; the second call must be
    # refused without writing anything, so the client cannot mistake it for a
    # success.
    test "a reused key with a different amount is a conflict and writes nothing", %{
      alice: alice,
      bob: bob
    } do
      attrs = %{from_id: alice.id, to_id: bob.id, amount: 100}
      assert_conflict(attrs, %{attrs | amount: 200})
    end

    test "a reused key with a different receiver is a conflict and writes nothing", %{
      alice: alice,
      bob: bob,
      external: external
    } do
      attrs = %{from_id: alice.id, to_id: bob.id, amount: 100}
      assert_conflict(attrs, %{attrs | to_id: external.id})
    end

    test "rejects a transfer larger than the sender's balance", %{alice: alice, bob: bob} do
      before = row_counts()

      assert {:error, :insufficient_funds} =
               transfer(%{from_id: alice.id, to_id: bob.id, amount: 1_001}, "k1")

      assert Ledger.balance(alice.id) == 1_000
      refute Repo.get_by(Transfer, idempotency_key: "k1")
      assert row_counts() == before
    end

    test "rejects a transfer to the same account", %{alice: alice} do
      before = row_counts()

      assert {:error, :same_account} =
               transfer(%{from_id: alice.id, to_id: alice.id, amount: 1}, "k1")

      assert row_counts() == before
    end

    test "rejects an unknown account", %{alice: alice} do
      before = row_counts()

      assert {:error, :not_found} =
               transfer(%{from_id: alice.id, to_id: -1, amount: 1}, "k1")

      assert {:error, :not_found} =
               transfer(%{from_id: -1, to_id: alice.id, amount: 1}, "k2")

      assert row_counts() == before
    end

    test "the external account can go negative", %{external: external, bob: bob} do
      assert {:ok, _} = transfer(%{from_id: external.id, to_id: bob.id, amount: 50}, "k1")
      assert Ledger.balance(external.id) == -1_050
      assert Repo.one(from e in Entry, select: sum(e.amount)) == Decimal.new(0)
    end
  end

  # Pays `first` under one key, then sends `second` under the same key.
  defp assert_conflict(first, second) do
    assert {:ok, _} = transfer(first, "reused")
    before = row_counts()

    assert {:error, :idempotency_conflict} = transfer(second, "reused")
    assert row_counts() == before
    assert Ledger.balance(first.from_id) == 1_000 - first.amount
  end

  describe "transfer/2 with a bad amount" do
    # Zero and negative are caught by the changeset's own validation. (The
    # database also has a check constraint, which would give an error on
    # :amount too, so the exact message is what proves the changeset did it.)
    for {name, amount, message} <- [
          {"zero", 0, "must be greater than %{number}"},
          {"negative", -5, "must be greater than %{number}"},
          {"float", 1.5, "is invalid"},
          {"nil", nil, "can't be blank"},
          {"text", "abc", "is invalid"}
        ] do
      test "rejects #{name} amount and writes nothing", %{alice: alice, bob: bob} do
        before = row_counts()

        assert {:error, %Ecto.Changeset{} = changeset} =
                 transfer(
                   %{from_id: alice.id, to_id: bob.id, amount: unquote(amount)},
                   "bad"
                 )

        assert {unquote(message), _} = changeset.errors[:amount]
        assert row_counts() == before
      end
    end

    # Documents actual behaviour: Ecto casts a numeric string to an integer, so
    # "100" is accepted as 100 sats rather than rejected.
    test "a numeric string amount is cast to an integer and accepted", %{
      alice: alice,
      bob: bob
    } do
      {entries, transfers} = row_counts()

      assert {:ok, %Transfer{amount: 100}} =
               transfer(%{from_id: alice.id, to_id: bob.id, amount: "100"}, "k1")

      assert row_counts() == {entries + 2, transfers + 1}

      assert Ledger.balance(bob.id) == 100
    end
  end

  describe "tags" do
    test "keep accented letters as plain ones, so María is maria, not mara" do
      assert account_fixture(%{name: "María José"}).tag =~ ~r/^mariajose#\d{4}$/
      assert account_fixture(%{name: "Ñoño"}).tag =~ ~r/^nono#\d{4}$/
    end
  end
end
