# The end-to-end test needs a live regtest Lightning network, so it runs only
# when asked for: `mix test --only e2e` (see test/e2e/l402_e2e_test.exs).
ExUnit.start(exclude: [:e2e])
Ecto.Adapters.SQL.Sandbox.mode(SatsLedger.Repo, :manual)

# Mark this worktree's test database with the worktree that owns it, re-asserted
# on every run (see config/test.exs). scripts/reclaim_test_dbs.sh reads it.
if mark = Application.get_env(:sats_ledger, :worktree_db_mark) do
  db = SatsLedger.Repo.config()[:database]
  quote_literal = fn s -> "'" <> String.replace(s, "'", "''") <> "'" end

  Ecto.Adapters.SQL.Sandbox.unboxed_run(SatsLedger.Repo, fn ->
    SatsLedger.Repo.query!(~s(COMMENT ON DATABASE "#{db}" IS #{quote_literal.(mark)}))
  end)
end
