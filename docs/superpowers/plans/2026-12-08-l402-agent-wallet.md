# L402 Agent Wallet Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Let an agent holding sats in sats_ledger pay for an L402-protected API over Lightning through a new MCP tool, `pay_l402`, with every payment recorded in the ledger and every failure case handled.

**Architecture:** A new `lightning` ledger account stands for sats that left through our LND node. `SatsLedger.Lightning` keeps one `lightning_payments` row per paid invoice and moves sats agent → lightning (debit) and lightning → agent (refund) with ordinary `Ledger.transfer/3` calls, keyed by the payment hash. `SatsLedger.L402` does the HTTP dance (402 → pay → retry with the token). A supervised `Reconciler` settles payments left in doubt. A Go demo API behind Lightning Labs' Aperture is the seller, on a docker-compose regtest network.

**Tech Stack:** Elixir/Phoenix/Ecto/LiveView (existing), `Req` against LND's REST API, Go (seller), Aperture, LND, bitcoind regtest, Docker Compose.

**Spec:** `docs/superpowers/specs/2026-12-08-l402-agent-wallet-design.md`

## Global Constraints

- Money is integer sats, never floats; balances are never stored; all entries sum to 0 (AGENTS.md).
- `Req` for all HTTP; **no new Hex dependencies** (use `Req.Test` for HTTP stubs; it ships with Req).
- `mix precommit` clean at the end of every task.
- The owner is new to Elixir: plain, idiomatic code, with a short comment wherever an OTP, locking or Lightning choice is non-obvious. Each task's PR/commit body carries a one-paragraph "how this works" note.
- Regtest only. No mainnet config anywhere.
- Unit tests never need a running Lightning network; the one end-to-end test is tagged `:e2e` and excluded by default.
- Fee budget: `max(10, ceil(amount_sat / 100))` sats. Invoice expiry safety margin: 30 seconds. Reconciler: runs every 30 s, touches rows untouched for 60 s.

## Review Focus

1. **Same idempotency key, different URL** → `{:error, :idempotency_conflict}`, nothing paid (Task 5 test).
2. **Seller returns 402 again after we paid** (token rejected) → agent gets an error that includes the preimage and macaroon; no second payment (Task 5 test).
3. **LND unreachable when paying** (connection refused) → row stays `pending`, agent gets `{:error, :payment_pending}`; the reconciler later finds "not found" and refunds (Tasks 5 and 6 tests).
4. **Two `pay_l402` calls with the same key at the same moment** → exactly one payment and one debit (Task 4 test, concurrent).
5. **Agent's grant revoked between calls** → revoked key refused before any debit (Task 7 test; the MCP plug already rejects revoked keys, and the test pins it).

## File Structure

| File | Responsibility |
|---|---|
| `priv/repo/migrations/20261208000001_add_lightning_account_kind.exs` | lightning account kind + `api_keys.lightning_daily_limit` |
| `priv/repo/migrations/20261208000002_create_lightning_payments.exs` | `lightning_payments` table |
| `lib/sats_ledger/ledger/account.ex`, `ledger.ex` (modify) | `lightning` kind, new authorizations, Lightning spending query |
| `lib/sats_ledger/signing.ex`, `auth.ex`, `auth/api_key.ex`, `controllers/agent_key_controller.ex`, `priv/playground/keys.js`, `priv/playground/wallet.html` (modify) | grant v2 with the Lightning limit |
| `lib/sats_ledger/lightning/node.ex` | behaviour for our Lightning node |
| `lib/sats_ledger/lightning/lnd.ex` | LND REST implementation |
| `lib/sats_ledger/lightning/payment.ex` | `lightning_payments` schema |
| `lib/sats_ledger/lightning.ex` | reserve / settle / lookups (the money side) |
| `lib/sats_ledger/l402.ex` | challenge parsing and the `fetch/4` flow |
| `lib/sats_ledger/lightning/reconciler.ex` | GenServer settling doubtful payments |
| `lib/sats_ledger_web/mcp/tools.ex` (modify) | `pay_l402` tool, `my_account` Lightning limit |
| `lib/sats_ledger_web/live/ledger_live.ex` (modify) | Lightning payments, live |
| `test/support/fake_node.ex` | in-test Lightning node |
| `demo/` | docker compose, Aperture config, Go paid API, setup script |
| `test/e2e/l402_e2e_test.exs` | end-to-end against the compose network |
| `README.md` (modify) | "Lightning and L402" section |

---

### Task 1: The `lightning` account and its ledger rules

**Files:**
- Create: `priv/repo/migrations/20261208000001_add_lightning_account_kind.exs`
- Modify: `lib/sats_ledger/ledger/account.ex`, `lib/sats_ledger/ledger.ex`, `priv/repo/seeds.exs`, `test/support/fixtures/ledger_fixtures.ex`
- Test: `test/sats_ledger/ledger_lightning_test.exs`

**Interfaces:**
- Produces:
  - Account kind `"lightning"` (`@kinds ~w(user external lightning)`; check constraint `kind_must_be_known` widened). Created only by seeds / fixture, never from input.
  - `Ledger.lightning_account!() :: Account.t()` (raises if missing).
  - New `Ledger.authorization` variants: `{:lightning, ApiKey.t()}` (sender = the key's account, receiver must be the lightning account) and `{:lightning_refund, ApiKey.t()}` (sender = lightning account, receiver = the key's account). Both set `transfer.api_key_id` to the key's id and skip the friends check. Lightning account may go negative (like external).
  - `Ledger.lightning_spent_today(api_key_id) :: integer()` = today's `{:lightning, key}` debits minus today's `{:lightning_refund, key}` refunds.
  - Existing `spent_today/1` (the `send` limit) excludes any transfer to or from the lightning account.
  - Errors: `:lightning_not_allowed` (key has no `lightning_daily_limit`), `:lightning_daily_limit_exceeded`, `:forbidden` (wrong receiver/sender for the variant).
  - Fixture: `lightning_account_fixture/0`.
  - This task's migration also adds `api_keys.lightning_daily_limit` (bigint, nullable, check `> 0` when set) and the `ApiKey` schema field, so tests can build keys with it; Task 2 adds the signing.

- [ ] **Step 1: Write the failing tests** (`ledger_lightning_test.exs`)

```elixir
test "a Lightning debit moves sats to the lightning account and skips the friends check"
  # agent account funded with 1_000; key with lightning_daily_limit: 500, no friendship
  assert {:ok, t} = Ledger.transfer(%{from_id: a.id, to_id: ln.id, amount: 300}, "ln:h1", {:lightning, key})
  assert t.api_key_id == key.id
  assert Ledger.balance(a.id) == 700 and Ledger.balance(ln.id) == 300

test "a key without a Lightning grant is refused"
  assert {:error, :lightning_not_allowed} = Ledger.transfer(..., {:lightning, %{key | lightning_daily_limit: nil}})

test "the Lightning limit counts debits minus refunds"
  # limit 500: debit 300, refund 100 → lightning_spent_today == 200; a 300 debit then fails, a 300 one passes only after another refund
  assert Ledger.lightning_spent_today(key.id) == 200
  assert {:error, :lightning_daily_limit_exceeded} = Ledger.transfer(%{... amount: 301}, "ln:h2", {:lightning, key})

test "Lightning spending does not use up the send limit"
  assert Ledger.spent_today(key.id) == 0

test "{:lightning, key} to a non-lightning account is forbidden"
  assert {:error, :forbidden} = Ledger.transfer(%{from_id: a.id, to_id: friend.id, amount: 1}, "x", {:lightning, key})

test "all entries still sum to 0"
```

- [ ] **Step 2: Run** `mix test test/sats_ledger/ledger_lightning_test.exs` — Expected: FAIL (unknown kind / clauses).
- [ ] **Step 3: Implement** the migration, the `@kinds` change, seeds (insert the lightning account if missing, like external), `lightning_account!/0`, the `authorize`/`check_friends`/`check_funds` clauses, `lightning_spent_today/1`, and the `spent_today_query` exclusion (subquery on `kind == "lightning"`). Comment why the lightning account row lock serializes Lightning payments (same hot-account trade-off as deposits; README mentions it).
- [ ] **Step 4: Run** the file, then `mix test` — Expected: PASS, existing suite unchanged.
- [ ] **Step 5: Commit** `feat: lightning ledger account and Lightning spending rules`

### Task 2: Grant v2: the owner signs the Lightning limit

**Files:**
- Modify: `lib/sats_ledger/signing.ex`, `lib/sats_ledger/auth.ex`, `lib/sats_ledger/auth/api_key.ex`, `lib/sats_ledger_web/controllers/agent_key_controller.ex`, `priv/playground/keys.js`, `priv/playground/wallet.html`
- Test: `test/sats_ledger_web/controllers/agent_key_controller_test.exs` (create or extend the existing agent-key tests)

**Interfaces:**
- Consumes: `api_keys.lightning_daily_limit` (Task 1).
- Produces: `Signing.grant_message(account_id, name, daily_limit, lightning_daily_limit, nonce)`, exact text:
  `"sats_ledger agent grant v2\naccount:#{a}\nname:#{n}\ndaily_limit:#{d}\nlightning_daily_limit:#{l}\nnonce:#{nonce}"` where `l` is `0` when no Lightning grant (stored as `nil`). `grant/5` in `keys.js` produces the identical string. `Auth.create_agent_key/2` accepts optional `lightning_daily_limit` (non-negative integer; `0`/absent → `nil`). `render_key/1` includes `lightning_daily_limit`.

- [ ] **Step 1: Write the failing tests:** creating a key with `lightning_daily_limit: 500` and a valid v2 signature stores 500; a v2 signature over limit 500 submitted with 5000 → `invalid_signature`; omitted → stored `nil`; the JSON response includes `lightning_daily_limit`.
- [ ] **Step 2: Run** them — FAIL.
- [ ] **Step 3: Implement** the v2 message (v1 is no longer produced; existing keys keep working because grants are only verified at creation — comment this), the `Auth` guard, the controller, and the wallet form: a "May pay over Lightning" checkbox revealing a "Lightning sats per day" number input; the agent-keys list shows the Lightning limit or "no Lightning".
- [ ] **Step 4: Run** `mix test` — PASS. Open `/` in a browser, create an agent key with and without Lightning, confirm both succeed.
- [ ] **Step 5: Commit** `feat: agent grants carry a signed Lightning daily limit`

### Task 3: Our Lightning node: behaviour, LND client, test double

**Files:**
- Create: `lib/sats_ledger/lightning/node.ex`, `lib/sats_ledger/lightning/lnd.ex`, `test/support/fake_node.ex`
- Modify: `config/config.exs`, `config/dev.exs`, `config/test.exs`, `config/runtime.exs`
- Test: `test/sats_ledger/lightning/lnd_test.exs`

**Interfaces:**
- Produces (`SatsLedger.Lightning.Node` behaviour; `SatsLedger.Lightning.node/0` returns the configured module, `config :sats_ledger, :lightning_node, SatsLedger.Lightning.LND`):

```elixir
@type invoice :: %{payment_hash: String.t(), amount_msat: non_neg_integer(), expires_at: DateTime.t(), destination: String.t()}
@type outcome :: {:succeeded, %{preimage: String.t(), fee_msat: non_neg_integer()}} | {:failed, String.t()} | :in_flight
@callback decode(payment_request :: String.t()) :: {:ok, invoice()} | {:error, term()}
@callback pay(payment_request :: String.t(), fee_limit_sat :: pos_integer()) :: {:ok, outcome()} | {:error, term()}
@callback track(payment_hash :: String.t()) :: {:ok, outcome()} | {:error, :not_found | term()}
```
  `payment_hash` and `preimage` are lowercase hex.
- `LND` uses `Req` with `config :sats_ledger, SatsLedger.Lightning.LND, url:, macaroon_hex:, cacertfile:, req_options: []` (runtime env: `LND_REST_URL`, `LND_MACAROON_HEX`, `LND_TLS_CERT`). Header `Grpc-Metadata-macaroon`. Endpoints: decode `GET /v1/payreq/{req}` (expiry = `timestamp + expiry`, `num_msat`); pay `POST /v2/router/send` with `payment_request`, `fee_limit_sat`, `timeout_seconds: 30`, `no_inflight_updates: true`, reading the newline-delimited JSON stream to its final `result.status` (`SUCCEEDED`/`FAILED`/`IN_FLIGHT`); track `GET /v2/router/track/{hash}` where the hash in the path is **base64url** of the raw bytes (comment: REST encodes `bytes` path params that way), `no_inflight_updates=true`; LND's "payment isn't initiated" error → `{:error, :not_found}`. A Req transport error on `pay` → `{:error, :unreachable}`.
- `test/support/fake_node.ex`: `SatsLedger.FakeNode` implementing the behaviour from an `Agent` the test sets up (`FakeNode.start(invoices: %{req => invoice}, pay: outcome_or_error, track: %{hash => result})`, `FakeNode.calls/0` returns the `pay` calls). Tests using it are `async: false`; `config/test.exs` sets `:lightning_node` to `SatsLedger.FakeNode`.

- [ ] **Step 1: Write failing tests** for `LND` with `Req.Test` stubs (via `req_options: [plug: {Req.Test, SatsLedger.Lightning.LND}]`): decode maps fields and computes `expires_at`; pay returns `{:ok, {:succeeded, %{preimage: hex, fee_msat: 1500}}}` from a two-line stream whose last line is `SUCCEEDED`; pay maps `FAILED` with `failure_reason` to `{:failed, "FAILURE_REASON_NO_ROUTE"}`; track builds the base64url path; track not-found → `{:error, :not_found}`; transport error → `{:error, :unreachable}`.
- [ ] **Step 2: Run** — FAIL.
- [ ] **Step 3: Implement** `Node`, `LND`, `FakeNode`, config.
- [ ] **Step 4: Run** `mix test` — PASS.
- [ ] **Step 5: Commit** `feat: Lightning node behaviour with an LND REST client`

### Task 4: `lightning_payments` and the money side

**Files:**
- Create: `priv/repo/migrations/20261208000002_create_lightning_payments.exs`, `lib/sats_ledger/lightning/payment.ex`, `lib/sats_ledger/lightning.ex`
- Test: `test/sats_ledger/lightning_test.exs`

**Interfaces:**
- Consumes: Task 1 authorizations, `lightning_account!/0`.
- Produces:
  - Table `lightning_payments`: `api_key_id` (ref, not null), `idempotency_key` (string, not null), `url` (text), `macaroon` (text), `payment_request` (text), `payment_hash` (string, not null), `amount_sat`, `fee_budget_sat`, `fee_msat` (bigint, nullable), `fee_sat` (bigint, nullable), `preimage` (string, nullable), `status` (`reserving | pending | succeeded | failed`), `failure_reason`, `debit_transfer_id`, `refund_transfer_id`, timestamps. Unique `(api_key_id, idempotency_key)`; unique `payment_hash`; index `status`.
  - Deviation from the spec's "one DB transaction" (decided here): the row is inserted first, then the debit, so `Ledger.transfer/3` keeps its own transaction and PubSub announcement; a crash between the steps leaves a `reserving` row the reconciler resolves. Nothing is ever paid before the debit commits.
  - `Lightning.reserve(ApiKey.t(), attrs) :: {:ok, Payment.t()} | {:existing, Payment.t()} | {:error, atom()}` with attrs `%{idempotency_key, url, macaroon, payment_request, payment_hash, amount_sat, fee_budget_sat}`. Order (comment why): insert the row as `reserving` → `Ledger.transfer(agent → lightning, amount + budget, "ln:" <> hash, {:lightning, key})` → mark `pending` with `debit_transfer_id`. A failed debit marks the row `failed` with the reason and returns `{:error, reason}`. Unique-violation on `(api_key_id, idempotency_key)` → `{:existing, row}` (or `{:error, :idempotency_conflict}` if the stored `url` differs). Unique-violation on `payment_hash` under another key → `{:error, :payment_hash_taken}`.
  - `Lightning.settle(Payment.t(), Node.outcome() | :never_paid) :: {:ok, Payment.t()}`, idempotent: `{:succeeded, ...}` → store preimage, `fee_msat`, `fee_sat = ceil(fee_msat/1000)`, refund `fee_budget_sat - fee_sat` if > 0 (key `"ln:<hash>:refund"`, `{:lightning_refund, key}`); `{:failed, r}` and `:never_paid` → refund `amount + budget` (if debited), status `failed`; `:in_flight` → unchanged. Broadcasts `{:lightning_payment, payment}` on topic `"lightning"` after commit.
  - `Lightning.subscribe/0`, `Lightning.get(api_key_id, idempotency_key)`, `Lightning.doubtful(older_than_seconds) :: [Payment.t()]` (status `reserving`/`pending`, `updated_at` older than the cutoff), `Lightning.recent(limit)`.

- [ ] **Step 1: Write failing tests:** reserve debits `amount + budget` and returns `pending`; reserve over the Lightning limit → `{:error, :lightning_daily_limit_exceeded}` and the row is `failed`, no debit; reserve twice with the same key → second is `{:existing, _}`, one debit; same key different url → `:idempotency_conflict`; same hash, other key → `:payment_hash_taken`; settle success with `fee_msat: 1_500` on budget 10 → `fee_sat == 2`, refund 8, `lightning_spent_today` drops by 8; settle failure refunds all; settling twice changes nothing; **concurrent**: two tasks reserve the same key at once → one debit (Review Focus 4); after every test, entries sum to 0 and lightning balance == sum of `amount_sat + fee_sat` over succeeded rows.
- [ ] **Step 2: Run** — FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** `mix test` — PASS.
- [ ] **Step 5: Commit** `feat: lightning payments recorded and settled in the ledger`

### Task 5: L402: parse the challenge and run the flow

**Files:**
- Create: `lib/sats_ledger/l402.ex`
- Modify: `config/*.exs` (`:l402_allowed_hosts`, `SatsLedger.L402, req_options: []`)
- Test: `test/sats_ledger/l402_test.exs`

**Interfaces:**
- Consumes: `Lightning.node/0` behaviour (Task 3), `Lightning.reserve/2`, `settle/2`, `get/2` (Task 4).
- Produces:
  - `L402.parse_challenge(header :: String.t()) :: {:ok, %{macaroon: String.t(), invoice: String.t()}} | :error` — accepts `L402` and `LSAT` schemes, any order/spacing of `macaroon="…"` and `invoice="…"`.
  - `L402.fetch(ApiKey.t(), url :: String.t(), max_sats :: pos_integer(), idempotency_key :: String.t()) :: {:ok, %{status: integer(), body: term(), paid_sat: non_neg_integer(), fee_sat: non_neg_integer(), payment: :none | :succeeded}} | {:error, atom() | map()}`
  - Flow: host:port not in `:l402_allowed_hosts` → `:host_not_allowed`. If `Lightning.get(key.id, idem)` finds a row: `succeeded` → GET with `Authorization: L402 <macaroon>:<preimage>` (no new payment); `pending`/`reserving` → `:payment_pending`; `failed` → `{:error, %{reason: :payment_failed, detail: reason}}`; different url → `:idempotency_conflict`. Otherwise GET; non-402 → return it with `payment: :none`; 402 without a parsable challenge → `:not_l402`; decode the invoice: amount 0 → `:amountless_invoice`; `rem(amount_msat, 1000) != 0` → `:sub_sat_invoice`; expires within 30 s → `:invoice_expired`; `amount + budget > max_sats` → `:over_max_sats`; then `reserve` → `pay` → `settle`; `{:error, :unreachable}` or `:in_flight` from `pay` → leave pending, return `:payment_pending`; failed → `:payment_failed`; succeeded → GET with the token and return. If that GET is a 402 again or a 5xx → `{:error, %{reason: :seller_rejected, status: s, macaroon: m, preimage: p}}` (Review Focus 2).

- [ ] **Step 1: Write failing tests** (seller via `Req.Test`, node via `FakeNode`): `parse_challenge` for L402, LSAT, reordered fields, garbage; happy path returns the body, `paid_sat: 100`, debit and refund recorded; each refusal above leaves zero debits and zero `FakeNode.calls()`; retry with the same key after success makes **no** second `pay` call and re-fetches with the token; same key, other URL → `:idempotency_conflict` (Review Focus 1); seller 402s again after payment → `:seller_rejected` with preimage (Review Focus 2); `pay` returns `{:error, :unreachable}` → `:payment_pending`, row `pending` (Review Focus 3).
- [ ] **Step 2: Run** — FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** `mix test` — PASS.
- [ ] **Step 5: Commit** `feat: L402 client that pays over Lightning from an agent's account`

### Task 6: Reconciler

**Files:**
- Create: `lib/sats_ledger/lightning/reconciler.ex`
- Modify: `lib/sats_ledger/application.ex`, `config/test.exs` (`config :sats_ledger, :start_reconciler, false`)
- Test: `test/sats_ledger/lightning/reconciler_test.exs`

**Interfaces:**
- Consumes: `Lightning.doubtful/1`, `settle/2`, node `track/1`.
- Produces: `Reconciler.run_once() :: :ok` (public, used by tests). GenServer: first run via `handle_continue` (comment why: don't block the supervisor's start), then every 30 s via `Process.send_after`. For each doubtful row older than 60 s: `reserving` with no debit transfer → `settle(:never_paid)` (marks failed, nothing to refund); otherwise `track(hash)`: outcome → `settle`; `{:error, :not_found}` → `settle(:never_paid)` (refund); other errors → leave it, log.

- [ ] **Step 1: Write failing tests:** pending row + track succeeded → settled with fee refund; pending + track not_found → refunded, `failed` (Review Focus 3, second half); pending + track error → unchanged; a row updated 10 s ago is skipped; ledger sums to 0 afterwards.
- [ ] **Step 2: Run** — FAIL.
- [ ] **Step 3: Implement**, add to the supervision tree after the Repo and PubSub, only when `:start_reconciler` is true.
- [ ] **Step 4: Run** `mix test` — PASS.
- [ ] **Step 5: Commit** `feat: reconciler settles Lightning payments left in doubt`

### Task 7: MCP tool `pay_l402`

**Files:**
- Modify: `lib/sats_ledger_web/mcp/tools.ex`
- Test: `test/sats_ledger_web/controllers/mcp_controller_test.exs`

**Interfaces:**
- Consumes: `L402.fetch/4`, `Ledger.lightning_spent_today/1`.
- Produces: tool `pay_l402` — description tells the model it pays real (here: regtest) sats over Lightning for an L402 API, only to allowed hosts, and must reuse the same `idempotency_key` when retrying; `inputSchema` requires `url` (string), `max_sats` (integer ≥ 1), `idempotency_key` (string); annotations `idempotentHint: true`. Result JSON: `%{status, body, paid_sat, fee_sat, payment}`; errors pass through as atoms/maps like `send`. `my_account` gains `lightning: %{limit, spent_today, left_today}` (or `lightning: nil` when not granted).

- [ ] **Step 1: Write failing tests** through the MCP endpoint (`tools/list` includes `pay_l402` with the three required args; `tools/call pay_l402` happy path with `Req.Test` + `FakeNode`; missing `idempotency_key` → tool error; key without grant → `lightning_not_allowed`; `my_account` shows the Lightning limit; **revoked key** → rejected before any debit (Review Focus 5)).
- [ ] **Step 2: Run** — FAIL.
- [ ] **Step 3: Implement**; update the module doc (agents can now pay over Lightning, only within the separately signed grant, only to allowed hosts).
- [ ] **Step 4: Run** `mix test` — PASS.
- [ ] **Step 5: Commit** `feat: pay_l402 MCP tool`

### Task 8: Live ledger shows Lightning payments

**Files:**
- Modify: `lib/sats_ledger_web/live/ledger_live.ex`
- Test: `test/sats_ledger_web/live/ledger_live_test.exs`

**Interfaces:**
- Consumes: `Lightning.subscribe/0`, `Lightning.recent/1`, `{:lightning_payment, payment}` messages.
- Produces: a "Lightning" panel: the lightning account's balance, and the 20 latest payments (time, agent key name, amount, fee, status as a badge: pending / succeeded / failed, host of the URL), updating on each message. The existing zero-sum check is unchanged and still passes.

- [ ] **Step 1: Write failing tests:** the panel renders recent rows; a broadcast `{:lightning_payment, p}` updates a row from pending to succeeded without reload.
- [ ] **Step 2: Run** — FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** `mix test` — PASS; check `/ledger` in a browser.
- [ ] **Step 5: Commit** `feat: Lightning payments on the live ledger page`

### Task 9: Demo network, Go seller, end-to-end test, README

**Files:**
- Create: `demo/docker-compose.yml`, `demo/aperture/aperture.yaml`, `demo/paid-api/main.go`, `demo/paid-api/go.mod`, `demo/paid-api/Dockerfile`, `demo/up.sh`, `demo/down.sh`, `demo/agent.md`, `test/e2e/l402_e2e_test.exs`
- Modify: `test/test_helper.exs` (`ExUnit.start(exclude: [:e2e])`), `README.md`

**Interfaces:**
- Network: `bitcoind` (regtest), LND `alice` (ours; REST published to host `localhost:8180`), `bob` (routing), `carol` (seller), `aperture` (host `localhost:8081`, `insecure: true`, `dbbackend: sqlite`, authenticator → carol, one service: `pathregexp: '^/v1/.*$'`, `address: paid-api:8090`, `protocol: http`, `price: 100`), `paid-api`. Images pinned to the current stable tags at build time (no `latest`).
- `paid-api` (Go, standard library only): `GET /v1/snapshot` → JSON `{"btc_usd": <number>, "block_height": <int>, "note": "paid with sats over L402"}` (values may be static or read from bitcoind; builder's choice); `GET /healthz`.
- `demo/up.sh`: `docker compose up -d --build`, wait for nodes, mine 101 blocks to alice and bob, open alice→bob and bob→carol channels (1,000,000 sats each, bob pushes liquidity so carol can receive), mine 6, write `demo/.env` with `LND_REST_URL=https://localhost:8180`, `LND_MACAROON_HEX`, `LND_TLS_CERT`, and print the next commands (`source demo/.env && mix phx.server`). Idempotent re-runs.
- `config :sats_ledger, :l402_allowed_hosts` in dev: `["localhost:8081"]`.
- `demo/agent.md`: how to connect Claude (MCP config pointing at `/mcp` with an agent key that has a Lightning grant) and the prompt used in the demo video.

- [ ] **Step 1: Write the e2e test** (`@moduletag :e2e`): fund an agent via deposit, grant Lightning 1_000/day, `L402.fetch(key, "http://localhost:8081/v1/snapshot", 200, uuid)` → `{:ok, %{status: 200, paid_sat: 100}}`; the same call again → no new payment; ledger sums to 0; lightning balance == 100 + fee.
- [ ] **Step 2: Build the demo stack; run** `demo/up.sh && source demo/.env && mix test --only e2e` — Expected: PASS.
- [ ] **Step 3: README** "Lightning and L402" section: what L402 is (402 + invoice + macaroon, preimage as proof), the flow diagram from the spec, the failure table, why the payment hash and the agent's idempotency key both matter (Aperture issues a new invoice per unauthenticated request), the separate signed grant, the reconciler, the lightning account as a hot row (trade-off and fix: split it), and how to run the demo.
- [ ] **Step 4: Run** `mix precommit` — clean.
- [ ] **Step 5: Commit** `feat: regtest demo network with a Go L402 seller, e2e test and README`
