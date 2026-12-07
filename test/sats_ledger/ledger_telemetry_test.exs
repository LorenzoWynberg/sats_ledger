defmodule SatsLedger.LedgerTelemetryTest do
  # Not async: the telemetry handler is global, so it would also receive the
  # transfer events of tests running at the same time.
  use SatsLedger.DataCase, async: false

  import SatsLedger.LedgerFixtures

  alias SatsLedger.Ledger

  @start [:sats_ledger, :transfer, :start]
  @stop [:sats_ledger, :transfer, :stop]

  setup do
    external = external_account_fixture()
    alice = account_fixture(%{name: "alice"})
    bob = account_fixture(%{name: "bob"})
    fund(external, alice, 1_000)

    # Attached only now, after the funding transfer above, so the events the
    # tests assert on can only come from the transfer the test itself makes.
    # A unique handler id, detached when the test ends, so handlers never leak.
    handler_id = "ledger-telemetry-test-#{System.unique_integer([:positive])}"
    test_pid = self()

    :telemetry.attach_many(
      handler_id,
      [@start, @stop],
      fn event, measurements, metadata, _config ->
        send(test_pid, {:telemetry, event, measurements, metadata})
      end,
      nil
    )

    on_exit(fn -> :telemetry.detach(handler_id) end)

    %{alice: alice, bob: bob}
  end

  test "a successful transfer emits start and stop with result :ok", %{alice: a, bob: b} do
    assert {:ok, _} = Ledger.transfer(%{from_id: a.id, to_id: b.id, amount: 100}, "t1")

    assert_receive {:telemetry, @start, _, %{amount: 100}}
    assert_receive {:telemetry, @stop, %{duration: duration}, %{result: :ok, replayed: false}}
    assert is_integer(duration)
  end

  test "a replayed transfer reports replayed: true", %{alice: a, bob: b} do
    attrs = %{from_id: a.id, to_id: b.id, amount: 100}
    {:ok, _} = Ledger.transfer(attrs, "t2")
    {:ok, _} = Ledger.transfer(attrs, "t2")

    assert_receive {:telemetry, @stop, _, %{result: :ok, replayed: false}}
    assert_receive {:telemetry, @stop, _, %{result: :ok, replayed: true}}
  end

  test "insufficient funds reports its error atom", %{alice: a, bob: b} do
    assert {:error, :insufficient_funds} =
             Ledger.transfer(%{from_id: a.id, to_id: b.id, amount: 5_000}, "t3")

    assert_receive {:telemetry, @start, _, %{amount: 5_000}}
    assert_receive {:telemetry, @stop, _, %{result: :insufficient_funds}}
  end

  test "a changeset failure reports :invalid", %{alice: a, bob: b} do
    assert {:error, %Ecto.Changeset{}} =
             Ledger.transfer(%{from_id: a.id, to_id: b.id, amount: -1}, "t4")

    assert_receive {:telemetry, @start, _, %{amount: -1}}
    assert_receive {:telemetry, @stop, _, %{result: :invalid}}
  end
end
