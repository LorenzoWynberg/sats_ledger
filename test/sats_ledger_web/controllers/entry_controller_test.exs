defmodule SatsLedgerWeb.EntryControllerTest do
  use SatsLedgerWeb.ConnCase, async: true

  import SatsLedger.LedgerFixtures

  alias SatsLedger.Ledger

  setup do
    alice = account_fixture(%{name: "alice"})
    bob = account_fixture(%{name: "bob"})
    make_friends([alice, bob])
    fund(external_account_fixture(), alice, 1_000)

    # Alice's entries, oldest to newest: +1000, -300, -200.
    {:ok, _} = transfer(%{from_id: alice.id, to_id: bob.id, amount: 300}, unique_key())
    {:ok, _} = transfer(%{from_id: alice.id, to_id: bob.id, amount: 200}, unique_key())

    %{alice: alice}
  end

  test "lists entries newest first, sums to the balance, and honours limit", %{
    conn: conn,
    alice: alice
  } do
    %{"data" => data} = conn |> get(~p"/api/accounts/#{alice.id}/entries") |> json_response(200)

    assert Enum.map(data, & &1["amount"]) == [-200, -300, 1_000]
    assert [%{"id" => _, "transfer_id" => _, "inserted_at" => _} | _] = data

    %{"balance" => balance} = conn |> get(~p"/api/accounts/#{alice.id}") |> json_response(200)
    assert Enum.sum(Enum.map(data, & &1["amount"])) == balance

    # limit keeps the newest entries.
    %{"data" => limited} =
      conn |> get(~p"/api/accounts/#{alice.id}/entries?limit=1") |> json_response(200)

    assert [%{"amount" => -200}] = limited
  end

  test "an unknown account is a 404", %{conn: conn} do
    response = conn |> get(~p"/api/accounts/0/entries") |> json_response(404)
    assert response == %{"errors" => %{"detail" => "not_found"}}
  end
end
