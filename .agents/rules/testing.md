# Tests

- Start processes with `start_supervised!/1`, which guarantees cleanup between tests.
- Never `Process.sleep/1` or `Process.alive?/1` in tests.
  - To wait for a process to finish, monitor it and assert on the DOWN message:

        ref = Process.monitor(pid)
        assert_receive {:DOWN, ^ref, :process, ^pid, :normal}

  - To make sure a process has handled earlier messages before the next call, use `_ = :sys.get_state(pid)`.
- Database tests run inside the SQL sandbox (`SatsLedger.DataCase`, `SatsLedgerWeb.ConnCase`): one connection per test, rolled back at the end. A test that needs real concurrency between connections (row locks, unique-index races) cannot run there: make it `async: false`, run each process's queries in `Ecto.Adapters.SQL.Sandbox.unboxed_run/2`, and delete the rows it committed in `on_exit`. `test/sats_ledger/ledger_concurrency_test.exs` is the example.

## Test types by area

| Area | Test type committed | Never committed | Probe tool |
|---|---|---|---|
| Ledger context (`test/sats_ledger/`) | Context tests against the sandboxed database (`DataCase`); a few `async: false` tests with real concurrent connections for locks and races; one telemetry test | Tests of schemas or changesets on their own; anything that mocks the database | `iex -S mix` with `SatsLedger.Ledger` calls against the dev database |
| Web controllers (`test/sats_ledger_web/controllers/`) | Controller tests through `ConnCase` (a request, then the status and the JSON body), one file per controller | Tests of `ErrorJSON`, `ChangesetJSON` or the router alone; a `fallback_controller_test.exs` (each error is asserted in the test of the controller that returns it) | `curl` against `mix phx.server` (the README has examples) |
| PriceServer (`test/sats_ledger/price_server_test.exs`) | GenServer tests with the Coinbase call stubbed through `Req.Test` | Tests that call the real Coinbase API; `Process.sleep` waits | `iex -S mix`: `SatsLedger.PriceServer.get()` and `crash/0` against the live API; the README shows it |
