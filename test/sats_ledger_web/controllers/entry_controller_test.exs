defmodule SatsLedgerWeb.EntryControllerTest do
  use SatsLedgerWeb.ConnCase, async: true

  import SatsLedger.LedgerFixtures

  alias SatsLedger.Ledger

  setup do
    alice = account_fixture(%{name: "alice"})
    bob = account_fixture(%{name: "bob"})
    fund(external_account_fixture(), alice, 1_000)

    # Alice's entries, oldest to newest: +1000, -300, -200.
    {:ok, _} = Ledger.transfer(%{from_id: alice.id, to_id: bob.id, amount: 300}, unique_key())
    {:ok, _} = Ledger.transfer(%{from_id: alice.id, to_id: bob.id, amount: 200}, unique_key())

    %{alice: alice}
  end

  test "lists entries newest first, and they sum to the balance", %{conn: conn, alice: alice} do
    %{"data" => data} = conn |> get(~p"/api/accounts/#{alice.id}/entries") |> json_response(200)

    assert Enum.map(data, & &1["amount"]) == [-200, -300, 1_000]
    assert [%{"id" => _, "transfer_id" => _, "inserted_at" => _} | _] = data

    %{"balance" => balance} = conn |> get(~p"/api/accounts/#{alice.id}") |> json_response(200)
    assert Enum.sum(Enum.map(data, & &1["amount"])) == balance
  end

  test "limit caps the number of entries, keeping the newest", %{conn: conn, alice: alice} do
    %{"data" => data} =
      conn |> get(~p"/api/accounts/#{alice.id}/entries?limit=1") |> json_response(200)

    assert [%{"amount" => -200}] = data
  end

  test "an invalid limit falls back to the default", %{conn: conn, alice: alice} do
    for limit <- ["abc", "0", "-1"] do
      %{"data" => data} =
        conn |> get(~p"/api/accounts/#{alice.id}/entries?limit=#{limit}") |> json_response(200)

      assert length(data) == 3
    end
  end

  test "an unknown account is a 404", %{conn: conn} do
    response = conn |> get(~p"/api/accounts/0/entries") |> json_response(404)
    assert response == %{"errors" => %{"detail" => "not_found"}}
  end
end
