import Config

# Configure your database
#
# The MIX_TEST_PARTITION environment variable can be used
# to provide built-in test partitioning in CI environment.
# Run `mix help test` for more information.
#
# Each git worktree gets its own test database, so agents gating in parallel
# worktrees never share rows or migrations. The name is a hash of the worktree
# path from `git rev-parse --show-toplevel` (never $PWD, which spells a
# symlinked path differently). test/test_helper.exs marks the database with
# that path; scripts/reclaim_test_dbs.sh reads the mark to drop the databases
# of removed worktrees.
git_path = fn flag ->
  case System.cmd("git", ["rev-parse", "--path-format=absolute", flag], stderr_to_stdout: true) do
    {out, 0} -> String.trim(out)
    _ -> nil
  end
end

worktree = git_path.("--show-toplevel")
clone = git_path.("--git-common-dir")

worktree_suffix =
  if worktree,
    do:
      "_" <> (:crypto.hash(:sha256, worktree) |> Base.encode16(case: :lower) |> binary_part(0, 8)),
    else: ""

config :sats_ledger,
       :worktree_db_mark,
       worktree && "pipeline-worktree;clone=#{clone};path=#{worktree}"

config :sats_ledger, SatsLedger.Repo,
  username: "postgres",
  password: "postgres",
  hostname: "localhost",
  database: "sats_ledger_test#{worktree_suffix}#{System.get_env("MIX_TEST_PARTITION")}",
  pool: Ecto.Adapters.SQL.Sandbox,
  pool_size: System.schedulers_online() * 2

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :sats_ledger, SatsLedgerWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "D6OzzOihSlUkXcpss4aLOH8zfrVLqx6R44H7iOCNgOO7SxDr4TuAg5ILGtPlC1iF",
  server: false

# Print only warnings and errors during test
config :logger, level: :warning

# Initialize plugs at runtime for faster test compilation
config :phoenix, :plug_init_mode, :runtime

# Sort query params output of verified routes for robust url comparisons
config :phoenix,
  sort_verified_routes_query_params: true

# Route PriceServer's HTTP through Req.Test stubs so no test reaches Coinbase.
config :sats_ledger, SatsLedger.PriceServer,
  req_options: [plug: {Req.Test, SatsLedger.PriceServer}]

# Password hashing is deliberately slow; tests hash many passwords, so they
# use a single PBKDF2 round. Never set this outside tests.
config :sats_ledger, :password_rounds, 1

# Tests never need a Lightning network: code under test pays through the
# in-test SatsLedger.FakeNode, and the LND client's own tests stub its HTTP.
config :sats_ledger, :lightning_node, SatsLedger.FakeNode

config :sats_ledger, SatsLedger.Lightning.LND,
  url: "http://lnd.test",
  macaroon_hex: "0201036c6e64",
  req_options: [plug: {Req.Test, SatsLedger.Lightning.LND}]

# The L402 client calls sellers through Req.Test stubs; the tests' seller is
# http://seller.test (port 80).
config :sats_ledger, SatsLedger.L402, req_options: [plug: {Req.Test, SatsLedger.L402}]
config :sats_ledger, :l402_allowed_hosts, ["seller.test:80"]

# The reconciler runs on a timer outside any test's database sandbox; tests
# call SatsLedger.Lightning.Reconciler.run_once/0 directly instead.
config :sats_ledger, :start_reconciler, false
