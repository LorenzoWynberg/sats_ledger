# SatsLedger

A small JSON API for a double-entry ledger of sats (satoshis, whole numbers of
bitcoin's smallest unit), built with Phoenix and Postgres. It also serves the
latest BTC/USD price, polled from Coinbase.

Money is always an integer number of sats, never a float.

## Run it

You need Elixir, Erlang and a local Postgres (the dev settings in
`config/dev.exs` expect user `postgres` / password `postgres` on `localhost`).

```sh
mix setup          # fetch deps, create + migrate the database, run the seeds
mix phx.server     # serves http://localhost:4000
```

Then make yourself an admin key (it is printed once, and only its hash is
stored):

```sh
mix sats.key admin "your name"
```

Two pages call the JSON API documented below:

- **http://localhost:4000/admin**, the admin console (sign in with the admin
  key): create people, deposit sats, issue each person a key, and fire bursts of
  concurrent payments, with a live check that every sat is accounted for.
- **http://localhost:4000**, the wallet (sign in with a person's key): their
  balance and payments, sending to others, and the command to connect an AI
  agent with their key.

`mix setup` also runs `priv/repo/seeds.exs`, which creates the **external
account**. On a fresh database it is account `1`. It stands for the world
outside the ledger and is the only account allowed to go negative. Use it as
the sender to bring sats into the ledger. It can only be created by the seeds:
`kind` is never accepted from the API, so a client cannot create an account
that is allowed to go negative.

`mix test` runs the tests (it creates and migrates the test database itself).
`mix precommit` is the full check: compile with warnings as errors, unlock
unused deps (`deps.unlock --unused`), format, test.
`mix test test/sats_ledger/ledger_concurrency_test.exs` runs the concurrency
test: it fires transfers from separate database connections at the same time
and shows that the account locks keep every balance correct and never let a
user account go negative.

## How the ledger works

- **Balances are sums of entries.** No account row stores a balance. Every
  transfer writes two entries, `-amount` on the sender and `+amount` on the
  receiver, and an account's balance is the sum of its entries (0 if it has
  none). A stored balance could drift out of step with the history behind it; a
  sum cannot. It also means all entries in the database always add up to 0.
- **A transfer is one database transaction.** Either the transfer and both
  entries are written, or nothing is.
- **User accounts cannot go below 0.** The funds check happens after the
  accounts are locked (next point), so two concurrent transfers cannot both
  spend the same sats.
- **Locks are taken in id order.** A transfer locks both accounts' rows
  (`SELECT ... ORDER BY id FOR UPDATE`) so nobody else can touch either account
  while it runs. Both rows are locked in a single query, lowest id first. If
  instead each transfer locked its own sender first, an A-to-B transfer and a
  B-to-A transfer running at once would each hold one lock and wait forever for
  the other (a deadlock). In id order, both ask for the lower id first, so one
  simply waits for the other to finish. A consequence: every deposit locks the
  external account, so deposits run one at a time.
- **Transfers are idempotent.** Every transfer needs an `Idempotency-Key` header
  (see below), so a client can safely retry after a timeout without paying twice.

## Keys

Every route except `GET /api/price` needs `Authorization: Bearer <key>`
(401 without a valid one). There are two kinds of key:

| | Admin key | Account key |
|---|---|---|
| Made with | `mix sats.key admin "name"` | `mix sats.key account <id> "name"`, or `POST /api/accounts/:id/keys` with an admin key |
| Sees | every account and balance | everyone's id and name, but only its own balance, entries and transfers |
| Sends | from any account, including deposits from the external account | only from its own account |
| Also | creates accounts, issues keys | |

Anything else is 403 `forbidden`. A key is `sk_` plus 32 random bytes; only its
SHA-256 hash is stored, so the database never holds a working key.
`mix sats.key revoke <id>` stops one at once.

## API

All routes are under `/api` and speak JSON. Send `content-type: application/json`
on requests with a body, and your key (see above). The routes:

| Method | Path | What it does |
|---|---|---|
| GET | `/api/accounts` | List every account with its balance |
| POST | `/api/accounts` | Create a user account |
| GET | `/api/accounts/:id` | Show an account and its balance |
| GET | `/api/accounts/:id/entries` | List an account's entries, newest first |
| POST | `/api/accounts/:id/keys` | Issue a key for an account (admin); the token is in the response only |
| GET | `/api/transfers` | List transfers, newest first; `account_id` narrows to one account |
| POST | `/api/transfers` | Move sats between two accounts |
| GET | `/api/price` | Latest BTC/USD price |

The responses below were captured from a real run on a fresh database. Ids,
timestamps and the price will differ on yours.

### Create an account: `POST /api/accounts`

Body: `{"name": "alice"}` (required, at most 255 characters). The account starts
with balance 0 and `kind` is always `"user"`.

```sh
curl -i -X POST http://localhost:4000/api/accounts \
  -H 'content-type: application/json' -d '{"name":"alice"}'
```

```
HTTP/1.1 201 Created

{"id":2,"name":"alice","balance":0,"kind":"user"}
```

### Show an account: `GET /api/accounts/:id`

```sh
curl -i http://localhost:4000/api/accounts/2
```

```
HTTP/1.1 200 OK

{"id":2,"name":"alice","balance":75000,"kind":"user"}
```

An id that does not exist, or is not a valid id at all (such as `abc`), is a 404.

### List entries: `GET /api/accounts/:id/entries`

Newest first. Takes an optional `limit` query parameter: the default is 50, the
maximum is 200 (larger values are capped), and anything that is not a positive
whole number falls back to 50. An unknown account is a 404, not an empty list.

```sh
curl -i 'http://localhost:4000/api/accounts/2/entries?limit=1'
```

```
HTTP/1.1 200 OK

{"data":[{"id":3,"inserted_at":"2026-12-07T05:33:26Z","amount":-25000,"transfer_id":2}]}
```

`amount` is negative for sats leaving the account and positive for sats arriving.

### Transfer: `POST /api/transfers`

Body: `from_id`, `to_id` and `amount` (a positive integer of sats, at most
`2_100_000_000_000_000`, the 21 million BTC supply, so a sum of entries can never
overflow the database's bigint). Header:
`Idempotency-Key`, any non-empty string up to 255 characters. Use a new one for
each new payment.

Deposit 100000 sats from the external account (id 1) into alice (id 2):

```sh
curl -i -X POST http://localhost:4000/api/transfers \
  -H 'content-type: application/json' -H 'Idempotency-Key: dep-1' \
  -d '{"from_id":1,"to_id":2,"amount":100000}'
```

```
HTTP/1.1 201 Created

{"id":1,"inserted_at":"2026-12-07T05:33:26Z","idempotency_key":"dep-1","amount":100000,"from_id":1,"to_id":2}
```

**Idempotency.** Sending the same request again with the same key writes
nothing and returns the stored transfer with **200** instead of 201:

```
HTTP/1.1 200 OK

{"id":1,"inserted_at":"2026-12-07T05:33:26Z","idempotency_key":"dep-1","amount":100000,"from_id":1,"to_id":2}
```

"Same request" means the same sender, receiver and amount. Reusing a key for a
*different* request is a mistake that would otherwise look like success, so it
is refused with 422 `idempotency_conflict` (here, `amount` 5 under `dep-1`):

```
HTTP/1.1 422 Unprocessable Content

{"errors":{"detail":"idempotency_conflict"}}
```

### Price: `GET /api/price`

```sh
curl -i http://localhost:4000/api/price
```

```
HTTP/1.1 200 OK

{"pair":"BTC-USD","fetched_at":"2026-12-07T05:33:04.289361Z","price":"47740.725"}
```

The price in this example is illustrative: it came from the live Coinbase API
at the moment the example was captured, so yours will differ. `price` is a
string so that no float ever appears in the JSON.

Behind this route is `SatsLedger.PriceServer`, a process that fetches the price
on start-up and then every 30 seconds, and keeps the last good value. A failed
fetch is logged and the old price is kept. Until the first fetch succeeds (for
example, right after boot, or when Coinbase is unreachable), the route answers
503 `not_ready`, and the server retries every 2 seconds instead of waiting the
full 30. A fetch gives up connecting after 2 seconds and waiting for the response
after 2.5 (4.5 in all), under the 5 second `GenServer.call` limit, so a hung Coinbase
cannot turn the route into a 500. The same 503 is returned for the moment a
crashed server is being restarted.

Settings, in `config/config.exs`:

- `config :sats_ledger, SatsLedger.PriceServer, req_options: []` is merged into
  every `Req` request (the tests use it to stub HTTP). The milliseconds between
  fetches default to 30_000 in `PriceServer`; an `interval:` key here overrides it.
- `config :sats_ledger, :price_server, SatsLedger.PriceServer` is the process
  the route reads from. Tests point it at their own instance.

## Errors

Every error body has the shape `{"errors": ...}`. The 4xx and 503 responses
below are produced by `SatsLedgerWeb.FallbackController`: a controller returns
`{:error, reason}` and the fallback turns it into JSON.

| Status | Body | When |
|---|---|---|
| 400 | `{"errors":{"detail":"missing_idempotency_key"}}` | `POST /api/transfers` without a non-empty `Idempotency-Key` header |
| 400 | `{"errors":{"detail":"invalid_idempotency_key"}}` | `POST /api/transfers` with an `Idempotency-Key` header that is not valid UTF-8 |
| 404 | `{"errors":{"detail":"not_found"}}` | unknown account id (in the URL, or `from_id` / `to_id` in a transfer) |
| 422 | `{"errors":{"detail":"insufficient_funds"}}` | the sender is a user account and its balance is below `amount` |
| 422 | `{"errors":{"detail":"same_account"}}` | `from_id` equals `to_id` |
| 422 | `{"errors":{"detail":"idempotency_conflict"}}` | the key was already used for a different request |
| 422 | `{"errors":{"amount":["must be greater than 0"]}}` | validation failure: field name mapped to a list of messages (also a missing `name`, a missing or non-integer `amount`, ...) |
| 503 | `{"errors":{"detail":"not_ready"}}` | `GET /api/price` before the first successful fetch |

Examples captured from the same run:

```
POST /api/transfers  (no Idempotency-Key header)
HTTP/1.1 400 Bad Request
{"errors":{"detail":"missing_idempotency_key"}}

GET /api/accounts/999
HTTP/1.1 404 Not Found
{"errors":{"detail":"not_found"}}

POST /api/transfers  (alice sends 9999999 sats, she has 75000)
HTTP/1.1 422 Unprocessable Content
{"errors":{"detail":"insufficient_funds"}}

POST /api/accounts  with body {}
HTTP/1.1 422 Unprocessable Content
{"errors":{"name":["can't be blank"]}}
```

The 503 body was not captured live (it only shows before the first fetch
completes); it comes straight from the fallback controller.

## Watch a crashed process restart

`SatsLedger.PriceServer` runs under a supervisor, which restarts any child that
crashes. You can see it happen. Start an IEx session with the app running:

```sh
iex -S mix
```

```elixir
iex> before = Process.whereis(SatsLedger.PriceServer)
#PID<0.298.0>
iex> SatsLedger.PriceServer.crash()
:ok
# an [error] log line shows "PriceServer crashed on purpose"
iex> Process.whereis(SatsLedger.PriceServer)
#PID<0.320.0>
iex> Process.whereis(SatsLedger.PriceServer) != before
true
```

The new process has a different pid, but the same registered name, so callers
never notice. A restart starts with an empty state: `get/0` (and `/api/price`)
answers `{:error, :not_ready}` / 503 for the moment it takes the new process to
fetch a price, then works again. (The pids you see will differ.)

## Telemetry

`Ledger.transfer/2` emits `[:sats_ledger, :transfer, :start | :stop | :exception]`
events (`:telemetry.span/3`). The `:stop` event carries `result` (`:ok`, an
error atom such as `:insufficient_funds`, or `:invalid` for a validation
failure) and, for successes, `replayed`. A summary and counter for these are
defined in `lib/sats_ledger_web/telemetry.ex`. No reporter is attached, so
nothing prints them by default: uncomment `Telemetry.Metrics.ConsoleReporter`
in that file to print the metrics to the console.

## For AI agents: MCP at `/mcp`

The ledger is also an [MCP](https://modelcontextprotocol.io) server, so an
agent such as Claude can use it as a set of tools. It speaks JSON-RPC over
plain HTTP POST (no streaming, no sessions) and lives in `SatsLedgerWeb.MCP`.

**An agent connects with an account key and acts as that one person.** Admin
keys are refused (403): an agent should hold the keys to one account, never to
all of them.

| Tool | Does |
|---|---|
| `my_account` | Your account and balance |
| `my_payments` | Payments into and out of your account |
| `list_accounts` | Everyone you can pay (ids and names; only your balance) |
| `get_price` | The BTC/USD price |
| `send` | Send sats from your account; `idempotency_key` required |

- **No way to name the sender.** `send` has no `from_id`: the sats always
  leave the key's own account, so an agent cannot spend anyone else's.
- **No deposits or new accounts.** Those need an admin key, which MCP refuses.
- **Retries are free.** Agents retry after a timeout or when they re-plan a
  step. A retry with the same `idempotency_key` returns the original payment
  (`"replayed": true`) instead of paying twice.

A tool's own failure (`insufficient_funds`, an unknown account) comes back as
a normal result with `isError: true` so the model can read it and correct
itself; JSON-RPC errors are only for malformed calls. Browser requests from
another site are refused (the Origin check MCP asks for), and `GET /mcp` is
405 since the server pushes nothing.

To connect Claude Code, the wallet page shows the command with your key in it:

```sh
claude mcp add --transport http sats-ledger http://localhost:4000/mcp \
  --header "Authorization: Bearer sk_..."
```

The `.mcp.json` in this repo does the same from inside the project, reading the
key from the `SATS_LEDGER_KEY` environment variable so no key is committed.
