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

  describe "create_account/1" do
    test "creates a user account even when asked for an external one" do
      assert {:ok, account} = Ledger.create_account(%{name: "carol", kind: "external"})
      assert account.kind == "user"
    end

    test "requires a name" do
      assert {:error, changeset} = Ledger.create_account(%{})
      assert %{name: ["can't be blank"]} = errors_on(changeset)
    end
  end

  describe "get_account/1" do
    test "finds an account by integer or string id", %{alice: alice} do
      assert {:ok, %{id: id}} = Ledger.get_account(alice.id)
      assert id == alice.id
      assert {:ok, %{id: ^id}} = Ledger.get_account(Integer.to_string(alice.id))
    end

    test "returns :not_found for a missing or malformed id" do
      assert {:error, :not_found} = Ledger.get_account(-1)
      assert {:error, :not_found} = Ledger.get_account("abc")
    end
  end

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
      assert {:error, :insufficient_funds} =
               Ledger.transfer(%{from_id: alice.id, to_id: bob.id, amount: 1_001}, "k1")

      assert Ledger.balance(alice.id) == 1_000
      refute Repo.get_by(Transfer, idempotency_key: "k1")
    end

    test "rejects a transfer to the same account", %{alice: alice} do
      assert {:error, :same_account} =
               Ledger.transfer(%{from_id: alice.id, to_id: alice.id, amount: 1}, "k1")
    end

    test "rejects an unknown account", %{alice: alice} do
      assert {:error, :not_found} =
               Ledger.transfer(%{from_id: alice.id, to_id: -1, amount: 1}, "k1")

      assert {:error, :not_found} =
               Ledger.transfer(%{from_id: -1, to_id: alice.id, amount: 1}, "k2")
    end

    test "rejects an amount that is not a positive integer", %{alice: alice, bob: bob} do
      for amount <- [0, -5, nil, "lots"] do
        assert {:error, %Ecto.Changeset{} = changeset} =
                 Ledger.transfer(%{from_id: alice.id, to_id: bob.id, amount: amount}, "k1")

        assert %{amount: [_]} = errors_on(changeset)
      end
    end

    test "the external account can go negative", %{external: external, bob: bob} do
      assert {:ok, _} = Ledger.transfer(%{from_id: external.id, to_id: bob.id, amount: 50}, "k1")
      assert Ledger.balance(external.id) == -1_050
      assert Repo.one(from e in Entry, select: sum(e.amount)) == Decimal.new(0)
    end
  end
end
