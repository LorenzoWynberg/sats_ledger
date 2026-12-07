# Tests

- Start processes with `start_supervised!/1`, which guarantees cleanup between tests.
- Never `Process.sleep/1` or `Process.alive?/1` in tests.
  - To wait for a process to finish, monitor it and assert on the DOWN message:

        ref = Process.monitor(pid)
        assert_receive {:DOWN, ^ref, :process, ^pid, :normal}

  - To make sure a process has handled earlier messages before the next call, use `_ = :sys.get_state(pid)`.
