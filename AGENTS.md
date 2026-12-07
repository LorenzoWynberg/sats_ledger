# sats_ledger

Rules for every change in this repository. Topic rules live in `.agents/rules/`; open only the chapters your change touches.

## Always

- Money is integer sats, never floats. A balance is never stored: it is the sum of the account's ledger entries, and the sum of all entries is always 0.
- The owner is new to Elixir and reviews the finished project: write plainly-structured, idiomatic code, with a short comment wherever an Elixir/OTP or locking choice is non-obvious.
- Use `Req` for HTTP; never `:httpoison`, `:tesla` or `:httpc`.
- Never add a dependency unless the issue asks for it.

## Commands

- `mix precommit` when you are done — it compiles with warnings as errors, unlocks unused deps, formats and tests. Fix everything it reports.
- `mix test test/path_test.exs` for one file; `mix test --failed` to rerun what failed.
- `mix help <task>` before using a task's options.
- `mix deps.clean --all` is almost never needed — avoid it.

## Rules by topic

| Topic | Chapter |
|---|---|
| Writing Elixir — data access, rebinding, modules, naming, OTP names, concurrency | [.agents/rules/elixir.md](.agents/rules/elixir.md) |
| Tests — process lifecycle, synchronisation, database sandbox | [.agents/rules/testing.md](.agents/rules/testing.md) |
| Phoenix routes and controllers | [.agents/rules/phoenix.md](.agents/rules/phoenix.md) |
| Ecto schemas, changesets, queries and migrations | [.agents/rules/ecto.md](.agents/rules/ecto.md) |
