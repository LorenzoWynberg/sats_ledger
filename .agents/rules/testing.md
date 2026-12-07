# Tests

- Start processes with `start_supervised!/1`, which guarantees cleanup between tests.
- Never `Process.sleep/1` or `Process.alive?/1` in tests.
  - To wait for a process to finish, monitor it and assert on the DOWN message:

        ref = Process.monitor(pid)
        assert_receive {:DOWN, ^ref, :process, ^pid, :normal}

  - To make sure a process has handled earlier messages before the next call, use `_ = :sys.get_state(pid)`.
- Database tests run inside the SQL sandbox (`SatsLedger.DataCase`, `SatsLedgerWeb.ConnCase`): one connection per test, rolled back at the end. A test that needs real concurrency between connections (row locks, unique-index races) cannot run there: make it `async: false`, run each process's queries in `Ecto.Adapters.SQL.Sandbox.unboxed_run/2`, and delete the rows it committed in `on_exit`. `test/sats_ledger/ledger_concurrency_test.exs` is the example.
