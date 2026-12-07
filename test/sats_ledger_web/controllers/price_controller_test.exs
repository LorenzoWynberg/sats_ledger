defmodule SatsLedgerWeb.PriceControllerTest do
  # Not async: Req.Test shared mode and Application env are global.
  use SatsLedgerWeb.ConnCase, async: false

  alias SatsLedger.PriceServer

  setup do
    Req.Test.set_req_test_to_shared()

    previous = Application.fetch_env!(:sats_ledger, :price_server)
    Application.put_env(:sats_ledger, :price_server, :price_controller_server)
    on_exit(fn -> Application.put_env(:sats_ledger, :price_server, previous) end)
    :ok
  end

  # The first poll runs in handle_continue; `:sys.get_state/1` returns only once it is done.
  defp start_server do
    pid = start_supervised!({PriceServer, name: :price_controller_server, interval: 60_000})
    _ = :sys.get_state(pid)
    pid
  end

  test "GET /api/price returns the latest price as a string", %{conn: conn} do
    Req.Test.stub(PriceServer, fn conn ->
      Req.Test.json(conn, %{
        "data" => %{"base" => "BTC", "currency" => "USD", "amount" => "65432.10"}
      })
    end)

    start_server()

    assert %{"pair" => "BTC-USD", "price" => "65432.10", "fetched_at" => fetched_at} =
             conn |> get(~p"/api/price") |> json_response(200)

    assert {:ok, %DateTime{}, 0} = DateTime.from_iso8601(fetched_at)
  end

  test "GET /api/price returns 503 not_ready before a successful fetch", %{conn: conn} do
    Req.Test.stub(PriceServer, fn conn -> Plug.Conn.send_resp(conn, 500, "nope") end)
    start_server()

    assert %{"errors" => %{"detail" => "not_ready"}} =
             conn |> get(~p"/api/price") |> json_response(503)
  end
end
