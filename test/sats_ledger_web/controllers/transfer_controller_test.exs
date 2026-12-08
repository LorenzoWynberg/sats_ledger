defmodule SatsLedgerWeb.TransferControllerTest do
  use SatsLedgerWeb.ConnCase, async: true

  import SatsLedger.LedgerFixtures

  alias SatsLedger.{Ledger, Signing}

  # `conn` is alice's wallet session with Idempotency-Key "key-1"; bodies sent
  # on it are signed by alice for that key (see `signed/1`). `admin` is the
  # admin-key conn without an Idempotency-Key, for tests that set their own.
  setup %{conn: admin} do
    alice = account_fixture(%{name: "alice"})
    bob = account_fixture(%{name: "bob"})
    make_friends([alice, bob])
    fund(external_account_fixture(), alice, 1_000)

    conn = put_req_header(session_conn(alice), "idempotency-key", "key-1")
    %{conn: conn, admin: admin, alice: alice, bob: bob}
  end

  # The body with the sender's signature for Idempotency-Key "key-1", as the wallet sends it.
  defp signed(%{from_id: from, to_id: to, amount: amount} = body) do
    sig = sign(from, Signing.payment_message(from, to, amount, "key-1"))
    Map.put(body, :signature, Base.url_encode64(sig, padding: false))
  end

  describe "GET /api/transfers" do
    test "lists transfers newest first, optionally for one account", ctx do
      carol = account_fixture(%{name: "carol"})
      make_friends([ctx.alice, carol])
      {:ok, t1} = transfer(%{from_id: ctx.alice.id, to_id: ctx.bob.id, amount: 1}, "l-1")
      {:ok, t2} = transfer(%{from_id: ctx.alice.id, to_id: carol.id, amount: 2}, "l-2")

      ids = fn conn -> for t <- json_response(conn, 200)["data"], do: t["id"] end

      assert [newest, next | _deposit] = ids.(get(ctx.admin, ~p"/api/transfers"))
      assert {newest, next} == {t2.id, t1.id}
      assert ids.(get(ctx.admin, ~p"/api/transfers?account_id=#{carol.id}")) == [t2.id]
      assert ids.(get(ctx.admin, ~p"/api/transfers?account_id=#{carol.id}&limit=x")) == [t2.id]
      assert json_response(get(ctx.admin, ~p"/api/transfers?account_id=999999"), 404)
    end
  end

  test "creates a transfer with 201", %{conn: conn, alice: alice, bob: bob} do
    conn =
      post(conn, ~p"/api/transfers", signed(%{from_id: alice.id, to_id: bob.id, amount: 400}))

    assert %{"id" => _, "from_id" => from_id, "to_id" => to_id, "amount" => 400} =
             json_response(conn, 201)

    assert {from_id, to_id} == {alice.id, bob.id}
  end

  test "a retried Idempotency-Key returns the same transfer with 200 and pays once", %{
    conn: conn,
    alice: alice,
    bob: bob
  } do
    body = signed(%{from_id: alice.id, to_id: bob.id, amount: 400})
    %{"id" => id} = conn |> post(~p"/api/transfers", body) |> json_response(201)

    assert %{"id" => ^id} = conn |> post(~p"/api/transfers", body) |> json_response(200)
    assert Ledger.balance(bob.id) == 400
  end

  test "a reused Idempotency-Key with a different body is a 422 conflict", %{
    conn: conn,
    alice: alice,
    bob: bob
  } do
    body = %{from_id: alice.id, to_id: bob.id, amount: 400}
    conn |> post(~p"/api/transfers", signed(body)) |> json_response(201)

    response =
      conn |> post(~p"/api/transfers", signed(%{body | amount: 500})) |> json_response(422)

    assert response == %{"errors" => %{"detail" => "idempotency_conflict"}}
    assert Ledger.balance(bob.id) == 400
  end

  test "requires the Idempotency-Key header", %{admin: admin, alice: alice, bob: bob} do
    for conn <- [admin, put_req_header(admin, "idempotency-key", "")] do
      conn = post(conn, ~p"/api/transfers", %{from_id: alice.id, to_id: bob.id, amount: 1})
      assert %{"errors" => %{"detail" => "missing_idempotency_key"}} = json_response(conn, 400)
    end

    assert Ledger.balance(bob.id) == 0
  end

  test "an Idempotency-Key that is not valid UTF-8 is a 400", %{
    admin: admin,
    alice: alice,
    bob: bob
  } do
    conn = put_req_header(admin, "idempotency-key", <<0xFF, 0xFE>>)
    conn = post(conn, ~p"/api/transfers", %{from_id: alice.id, to_id: bob.id, amount: 1})

    assert %{"errors" => %{"detail" => "invalid_idempotency_key"}} = json_response(conn, 400)
    assert Ledger.balance(bob.id) == 0
  end

  test "maps ledger errors to statuses", %{conn: conn, alice: alice, bob: bob} do
    cases = [
      {%{from_id: alice.id, to_id: bob.id, amount: 5_000}, 422, "insufficient_funds"},
      {%{from_id: alice.id, to_id: alice.id, amount: 1}, 422, "same_account"},
      {%{from_id: alice.id, to_id: 0, amount: 1}, 404, "not_found"}
    ]

    for {body, status, detail} <- cases do
      response = conn |> post(~p"/api/transfers", signed(body)) |> json_response(status)
      assert response == %{"errors" => %{"detail" => detail}}
    end
  end

  test "returns 422 with field errors for an invalid amount", %{
    conn: conn,
    alice: alice,
    bob: bob
  } do
    conn = post(conn, ~p"/api/transfers", signed(%{from_id: alice.id, to_id: bob.id, amount: -1}))
    assert %{"errors" => %{"amount" => [_]}} = json_response(conn, 422)
  end

  # Ids outside Postgres's bigint range cannot be sent to the database at all;
  # they must come back as a 422 changeset error, never a raise (a 500).
  test "returns 422 for an id below the bigint range", %{conn: conn, alice: alice, bob: bob} do
    for body <- [
          %{from_id: -(10 ** 30), to_id: bob.id, amount: 1},
          %{from_id: alice.id, to_id: -(10 ** 30), amount: 1}
        ] do
      conn = post(conn, ~p"/api/transfers", body)
      assert %{"errors" => %{}} = errors = json_response(conn, 422)
      assert [_] = errors["errors"] |> Map.values() |> List.flatten()
    end
  end
end
