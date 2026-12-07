defmodule SatsLedger.PriceServerTest do
  # Not async: Req.Test shared mode lets the GenServer process see our stubs.
  use ExUnit.Case, async: false

  alias SatsLedger.PriceServer

  setup do
    Req.Test.set_req_test_to_shared()
    :ok
  end

  defp stub_price(amount) do
    Req.Test.stub(PriceServer, fn conn ->
      Req.Test.json(conn, %{"data" => %{"base" => "BTC", "currency" => "USD", "amount" => amount}})
    end)
  end

  defp stub_status(status) do
    Req.Test.stub(PriceServer, fn conn -> Plug.Conn.send_resp(conn, status, "nope") end)
  end

  # Starts an extra instance under its own name. The first poll runs in
  # handle_continue; `:sys.get_state/1` returns only once it has finished.
  defp start_server(name) do
    pid = start_supervised!({PriceServer, name: name, interval: 60_000})
    _ = :sys.get_state(pid)
    pid
  end

  test "get returns :not_ready before any successful fetch" do
    stub_status(500)
    start_server(:price_not_ready)

    assert PriceServer.get(:price_not_ready) == {:error, :not_ready}
  end

  test "a 200 response stores the price as a Decimal" do
    stub_price("65432.10")
    start_server(:price_ok)

    assert {:ok, %{price: price, fetched_at: %DateTime{}}} = PriceServer.get(:price_ok)
    assert Decimal.equal?(price, Decimal.new("65432.10"))
  end

  test "a 500 response keeps the previous price" do
    stub_price("65432.10")
    pid = start_server(:price_keeps)
    {:ok, before_failure} = PriceServer.get(:price_keeps)

    stub_status(500)
    send(pid, :poll)
    _ = :sys.get_state(pid)

    assert PriceServer.get(:price_keeps) == {:ok, before_failure}
  end

  test "a crashed server is restarted by its supervisor under a new pid" do
    stub_price("1.00")
    old_pid = start_server(:price_crash)
    ref = Process.monitor(old_pid)

    PriceServer.crash(:price_crash)
    assert_receive {:DOWN, ^ref, :process, ^old_pid, _reason}, 1_000

    # wait_for_restart/2 only returns a pid different from the old one; the
    # restarted server also re-polls on boot, so it serves a price again.
    _new_pid = wait_for_restart(:price_crash, old_pid)
    assert {:ok, %{price: %Decimal{}}} = PriceServer.get(:price_crash)
  end

  # The supervisor restarts the child right after the :DOWN; poll the name
  # (no sleep) until the new process has registered. Bounded, so a server that
  # never comes back fails the test instead of hanging it.
  @max_restart_checks 10_000

  defp wait_for_restart(name, old_pid, checks_left \\ @max_restart_checks)

  defp wait_for_restart(name, _old_pid, 0) do
    flunk("#{inspect(name)} was not restarted after #{@max_restart_checks} checks")
  end

  defp wait_for_restart(name, old_pid, checks_left) do
    case GenServer.whereis(name) do
      pid when is_pid(pid) and pid != old_pid ->
        _ = :sys.get_state(pid)
        pid

      _ ->
        :erlang.yield()
        wait_for_restart(name, old_pid, checks_left - 1)
    end
  end
end
