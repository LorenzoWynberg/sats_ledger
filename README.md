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

Open **http://localhost:4000**, create your account (name, email, password;
nothing is emailed), and make your 12 words. Then make yourself the first
admin:

```sh
mix sats.admin you@example.com
```

Everything happens in that one page, the wallet. Its tabs: **Home** (balance
and activity), **Pay**, **Friends** (your tag, adding friends, invite links),
and **Me** (your name, AI agent keys with a daily limit, and bursts of
concurrent payments to try to break the ledger). An admin's wallet has one
more, **Admin**: everyone and their balances, adding sats (each deposit signed
by the admin's wallet), and password reset links. (`/admin` leads to that tab.)

Admins also get **http://localhost:4000/ledger**, the ledger live: every
balance, the latest transfers, and the check that all entries sum to 0,
updated the moment a payment commits. It is a Phoenix LiveView: one Elixir
process per open page, holding the page's state on the server and pushing
only what changed over a websocket. `Ledger.transfer` announces each new
transfer on a PubSub topic after its transaction commits, and every open page
is subscribed. A burst of payments is read from the database once, not once
per payment: the page takes every transfer message already waiting in its
mailbox before it reloads. A **Lightning** panel lists the 20 latest
Lightning payments (host, agent key, amount, fee, status) and what the
lightning account has paid out; `SatsLedger.Lightning` announces each status
change on its own PubSub topic, so a payment turns from pending to succeeded
or failed there as it happens. The transfer filter has a Lightning kind of
its own: payments between people never include Lightning debits or refunds.

`mix setup` also runs `priv/repo/seeds.exs`, which creates the **external
account**. On a fresh database it is account `1`. It stands for the world
outside the ledger and may go negative. Use it as the sender to bring sats into
the ledger. The seeds also create the **lightning account**, which stands for
sats that left through our Lightning node and may go negative too. Both can
only be created by the seeds: `kind` is never accepted from the API, so a
client cannot create an account that is allowed to go negative.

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
  external account, so deposits run one at a time; likewise every Lightning
  payment and refund locks the lightning account.
- **Transfers are idempotent.** Every transfer needs an `Idempotency-Key` header
  (see below), so a client can safely retry after a timeout without paying twice.

## Who can do what

Nobody, the server and its admins included, can spend a person's sats without
them. Every payment out of a user account carries authority the server cannot
make up, checked inside the transfer's transaction under the same lock as the
funds check:

| Caller | How they prove it | Reads | Sends |
|---|---|---|---|
| Admin | their own wallet, if the account is an admin's (`mix sats.admin`) | every account | deposits only (from the external account), each signed by their wallet; makes password reset links |
| Script | an admin key, `mix sats.key admin "name"`, for curl and automation | every account | the same as an admin, without signing |
| Person | email and password to sign in; an Ed25519 key made from 12 words, in the browser, to pay | their own account; their friends' names | to their friends, each payment signed with their key |
| Agent | an agent key the person made in their wallet | the person's account; their friends' names | to the person's friends, up to a daily limit the person signed |

**Two locks, like a banking app.** The email and password sign in to the
server (`POST /api/register`, `POST /api/session`): a 12-hour session token
that reads the account and does everyday things (friends, your name). The
password is stored as a salted PBKDF2-SHA256 hash (600,000 rounds, from
Erlang's own `:crypto`). Paying needs the second lock: after the first sign-in
the wallet makes 12 words (BIP39) in the browser, derives an Ed25519 key from
them and registers only the public key (`POST /api/wallet_key`), once. No one
can swap it afterwards, admins and anyone who learns the password included.

**Friends.** Every user account has a tag such as `ana#4821`: its name boiled
down to letters and digits, plus 4 random digits. The tag never changes, even
when the person renames themselves (`PATCH /api/me`). A person sees, and may
pay, only their friends. Asking someone by their tag (`POST /api/friends`)
sends a request they accept or decline in their wallet; until then neither
can pay the other, and asking someone who already asked you counts as
accepting. Only the person asked can accept, never their agent, since
accepting lets the agent pay them. An invite link (`POST /api/invites`) skips
the request: whoever signs up with it starts as a friend, signing up being
their yes. Nothing is emailed; the person shares the link however they like.
Friendship is mutual. The friends check runs inside the transfer's
transaction, so it holds for wallets and agents alike; deposits go to anyone.

**Signed payments.** Each payment carries the owner's signature over `from`,
`to`, `amount` and the `Idempotency-Key`, so a stolen password or session
token shows balances but moves nothing, and a signed payment cannot be
altered or reused under another key.

**Forgotten password.** No email is sent: an admin makes a one-time reset
link in the Admin tab (`POST /api/accounts/:id/reset_code`) and hands it over
(`POST /api/password_reset`). It changes only the password; the sats still
need the person's 12 words or passkey, so an admin cannot use it to spend.

**On a device.** Every device must be protected with a passkey or a 6-digit
PIN before the wallet opens; the 12 words are then only a backup, for a new
device or a forgotten PIN.

- A passkey seals the words with its PRF secret (an AES-GCM key), so a
  fingerprint, face or device PIN unlocks them.
- A 6-digit PIN is only a million values, too few to protect the words on
  its own: a copy of the browser's storage could be tried against every PIN
  in seconds. So the words are sealed with a key made from the PIN *and* a
  random secret the server keeps for that device (`POST /api/device_pins`).
  The server gives the secret back only for the right PIN
  (`POST /api/device_pins/check`), and after 5 wrong PINs in a row it deletes
  it, so the person unlocks with their 12 words and picks a new PIN. The
  check locks the row (`FOR UPDATE`), so guesses sent at once can't slip
  past the limit. The server alone can't open the words: it never has them.

Unlocking holds for the whole site (the wallet and the live ledger) in that
tab only, and locks again on a hard reload, after 15 minutes without a click
or key, on Lock or sign-out, or when the tab closes.

**Confirming payments.** On the Me tab a person can ask for their PIN or
passkey before each payment (`confirm_payments`). Turning it off asks too.
This is the wallet's own check, like a banking app's, not the server's: the
signature already proves the payment came from the person's key. Agents are
not affected; they have their daily limit.

**Agents.** In the wallet, a person names an agent and a daily limit and signs
that grant; the server makes an `sk_` key for it and shows it once
(`POST /api/agent_keys`; list and revoke with `GET` / `DELETE`). Its payments
count against the limit (sats sent since midnight UTC), summed under the
sender's row lock so two payments cannot both squeeze under it. The person
may also tick "May pay over Lightning" and sign a separate Lightning daily
limit in the same grant (`lightning_daily_limit`; absent means no
Lightning).

Keys and reset codes are 32 random bytes; only their SHA-256 hash is stored.
`mix sats.key revoke <id>` stops any key at once.

**What this does not do.** There is no admin recovery: if a person loses their
12 words and every device they unlocked, the account is gone for good. That is
the price of the server not being able to spend for them. This is a demo, too:
the 12 words are not compatible with any bitcoin wallet (they only make this
ledger's signing key), sessions cannot be revoked before they expire, and
signing in has no rate limit or second factor.

## API

All routes are under `/api` and speak JSON. Send `content-type: application/json`
on requests with a body, and `Authorization: Bearer <token>` (an `sk_` key or a
wallet session token, see above) on all but the public routes. The routes:

| Method | Path | What it does |
|---|---|---|
| GET | `/api/accounts` | Every account (admin), or you and your friends; only your own balance |
| GET | `/api/accounts/:id` | Show an account and its balance |
| GET | `/api/accounts/:id/entries` | List an account's entries, newest first |
| POST | `/api/accounts/:id/reset_code` | A one-time password reset link for a person (admin) |
| GET | `/api/transfers` | List transfers, newest first; `account_id` narrows to one account |
| POST | `/api/transfers` | Move sats: a deposit (admin), a signed payment (wallet), or an agent's |
| GET, POST, DELETE | `/api/agent_keys` | A wallet's agent keys: list, create from a signed grant, revoke |
| GET, PATCH | `/api/me` | Your account, with your tag; `PATCH` with `name`, or `confirm_payments` (wallet only) |
| POST | `/api/device_pins` | Set this device's PIN: `device_id`, `pin` (6 digits); returns its `secret` (wallet only) |
| POST | `/api/device_pins/check` | The device's `secret` for the right PIN; 5 wrong in a row erase it (wallet only) |
| DELETE | `/api/device_pins/:device_id` | Forget this device's PIN (wallet only) |
| POST | `/api/friends` | Ask someone by tag: `{"tag": "ana#4821"}`; `status` is `requested` (201) or `friends` (200) |
| GET | `/api/friend_requests` | Your open requests: `incoming` to answer, `outgoing` waiting on others |
| POST | `/api/friend_requests/:id/accept` | Accept the request from account `:id` (wallet only) |
| DELETE | `/api/friend_requests/:id` | Decline a request from `:id`, or cancel yours to `:id` |
| POST | `/api/invites` | A sign-up link (`invite_url`); whoever signs up with it becomes your friend |
| GET | `/api/invites/:token` | Who sent an invite (public) |
| GET | `/api/price` | Latest BTC/USD price (public) |
| POST | `/api/register` | Sign up: `name`, `email`, `password` (8+ characters), optional `invite` (public) |
| POST | `/api/session` | Sign in: `email`, `password`, for a session token (public) |
| POST | `/api/password_reset` | A new `password` with an admin's reset `code` (public) |
| POST | `/api/wallet_key` | Register the public key made from your 12 words, once |

The responses below were captured from a real run on a fresh database. Ids,
timestamps and the price will differ on yours.

### Sign up: `POST /api/register`

Body: `{"name": "alice", "email": "alice@example.com", "password": "..."}`. The
account starts with balance 0 and `kind` is always `"user"`. The reply carries
a session token, as signing in (`POST /api/session`) does.

```sh
curl -i -X POST http://localhost:4000/api/register \
  -H 'content-type: application/json' \
  -d '{"name":"alice","email":"alice@example.com","password":"correct horse"}'
```

```
HTTP/1.1 201 Created

{"token":"SFMyNTY...","account_id":2}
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
each new payment. From a wallet session the body also needs `signature`: the
sender's Ed25519 signature (base64url) of

```
sats_ledger payment v1
from:<from_id>
to:<to_id>
amount:<amount>
key:<Idempotency-Key>
```

With an admin key, deposit 100000 sats from the external account (id 1) into alice (id 2):

```sh
curl -i -X POST http://localhost:4000/api/transfers \
  -H "authorization: Bearer $ADMIN_KEY" \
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
| 401 | `{"errors":{"detail":"unauthorized"}}` | no valid key or session token; a failed sign-in |
| 403 | `{"errors":{"detail":"forbidden"}}` | the caller may not do this: another person's account, an admin sending from a user account, an agent sending from an account not its own |
| 409 | `{"errors":{"detail":"already_set_up"}}` | a wallet key for an account that already has one (`key_in_use`: these words already belong to another account) |
| 404 | `{"errors":{"detail":"not_found"}}` | unknown account id (in the URL, or `from_id` / `to_id` in a transfer) |
| 422 | `{"errors":{"detail":"insufficient_funds"}}` | the sender is a user account and its balance is below `amount` |
| 422 | `{"errors":{"detail":"same_account"}}` | `from_id` equals `to_id` (or you added your own tag) |
| 422 | `{"errors":{"detail":"not_a_friend"}}` | a person or agent paying someone who is not their friend |
| 422 | `{"errors":{"detail":"idempotency_conflict"}}` | the key was already used for a different request |
| 422 | `{"errors":{"detail":"invalid_signature"}}` | a wallet payment or agent grant whose signature is missing or not the owner's for exactly this request |
| 422 | `{"errors":{"detail":"daily_limit_exceeded"}}` | an agent's payment would pass the daily limit its owner signed |
| 422 | `{"errors":{"detail":"invalid_reset_code"}}` | a reset code that is unknown or already used (`invalid_invite`: an invite that is forged or older than a week) |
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

**An agent connects with an agent key and acts for that one person, within the
daily limit they signed.** Admin keys and wallet sessions are refused (403).

| Tool | Does |
|---|---|
| `my_account` | Your account, tag, balance and what is left of today's limit; `lightning: {limit, spent_today, left_today}`, or `null` without a Lightning grant |
| `my_payments` | Payments into and out of your account |
| `list_friends` | You and your friends, the only people you can pay (only your balance) |
| `add_friend` | Ask someone by their tag; they accept in their wallet |
| `invite_friend` | A sign-up link to give someone new; whoever signs up with it becomes a friend |
| `get_price` | The BTC/USD price |
| `send` | Send sats from your account; `idempotency_key` required |
| `pay_l402` | Fetch a URL that charges over Lightning (L402), paying from your account: `url`, `max_sats`, `idempotency_key`. Allowed hosts only; reuse the key on retry. If the seller fails after payment, the error carries the macaroon and preimage |

- **No way to name the sender.** `send` has no `from_id`: the sats always
  leave the key's own account, so an agent cannot spend anyone else's.
- **A daily limit.** A `send` that would pass it fails with
  `daily_limit_exceeded`. A retry of a payment already made still answers.
- **Friends only.** `send` to anyone else fails with `not_a_friend`.
- **No deposits.** Those need an admin key, which MCP refuses. Inviting costs
  nothing: a new account starts at 0 sats.
- **Retries are free.** Agents retry after a timeout or when they re-plan a
  step. A retry with the same `idempotency_key` returns the original payment
  (`"replayed": true`) instead of paying twice.
- **Lightning needs its own grant.** `pay_l402` works only for a key whose
  owner signed a Lightning daily limit, and only towards allowed hosts. See
  [Lightning and L402](#lightning-and-l402).

A tool's own failure (`insufficient_funds`, an unknown account) comes back as
a normal result with `isError: true` so the model can read it and correct
itself; JSON-RPC errors are only for malformed calls. Browser requests from
another site are refused (the Origin check MCP asks for), and `GET /mcp` is
405 since the server pushes nothing.

To connect Claude Code, create an agent key in the wallet; it shows the command
with the key in it:

```sh
claude mcp add --transport http sats-ledger http://localhost:4000/mcp \
  --header "Authorization: Bearer sk_..."
```

The `.mcp.json` in this repo does the same from inside the project, reading the
key from the `SATS_LEDGER_KEY` environment variable so no key is committed.

## Lightning and L402

An agent holding sats here can buy from a paid API over Lightning: it calls
`pay_l402`, and sats_ledger checks its limits, records the payment in the
ledger, pays the invoice from our LND node, and hands back the data. Regtest
only: there is no mainnet config anywhere.

### What L402 is

HTTP has had a status for this since 1997: `402 Payment Required`. L402 gives
it a protocol. The seller answers an unpaid request with a 402 and a header:

```text
WWW-Authenticate: L402 macaroon="AgEE...", invoice="lnbcrt1u1p..."
```

- The **invoice** is a Lightning payment request for the price. It commits to
  a **payment hash**, the SHA-256 of a secret only the seller's node knows.
- The **macaroon** is a bearer token, also bound to that payment hash, and
  useless on its own.
- Paying the invoice is what reveals the secret, the **preimage**. Lightning
  hands it back to the payer only when the payment settles, so holding it is
  proof of payment.
- The buyer sends the request again with `Authorization: L402 <macaroon>:<preimage>`.
  The seller checks that `sha256(preimage)` matches the hash in the macaroon,
  and lets it through. No account, no API key, no card: the payment is the
  credential.

Here the seller side is Lightning Labs' **Aperture**, a reverse proxy that
does all of that in front of any HTTP API. sats_ledger is the buyer: a
custodian paying on its agents' behalf (`SatsLedger.L402`).

### The flow

```text
agent ──MCP pay_l402(url, max_sats, idempotency_key)──▶ sats_ledger
  1. GET url                              ──▶ Aperture ─▶ 402 + macaroon + invoice
  2. decode the invoice with our node: amount, payment hash, expiry
  3. refuse before anything moves: host not allowed, invoice expiring,
     not whole sats, amount + fee budget > max_sats, over the Lightning
     daily limit, not enough balance
  4. lightning_payments row, then a ledger transfer agent → lightning
     for amount + fee budget (key "ln:<hash>")
  5. pay from alice (ours) ──▶ bob (routes) ──▶ carol (the seller's node)
  6. succeeded: store preimage + real fee, refund the unused fee budget
     failed:    refund everything (key "ln:<hash>:refund")
     no answer: leave it pending for the reconciler
  7. GET url with Authorization: L402 <macaroon>:<preimage> ──▶ the data
```

The fee budget is `max(10, ceil(amount / 100))` sats, reserved up front and
sent to LND as the fee limit, so a route that would cost more fails instead of
overspending. LND reports fees in millisats; the ledger keeps whole sats and
rounds the fee **up**, so the custodian never under-charges.

### When it goes wrong

Each of these has a test (`test/sats_ledger/l402_test.exs`,
`lightning_test.exs`, `lightning_concurrency_test.exs`,
`lightning/reconciler_test.exs`, and the MCP controller test):

| What happens | What sats_ledger does |
|---|---|
| Invoice expired, or expires within 30 s | refused before any debit |
| Amount + fee budget over `max_sats` | refused before any debit |
| Key has no Lightning grant, or it is used up for today | refused before any debit (`lightning_not_allowed`, `lightning_daily_limit_exceeded`) |
| Not enough balance | refused before any debit |
| Invoice for a fraction of a sat, or for no amount | refused before any debit |
| Host not on the allow-list | refused before any request is made |
| Seller sends a malformed 402, or rate-limits us (429) | clear error, nothing paid |
| No route, or the payment fails | full refund; payment `failed` |
| Our node is unreachable, or we crash after the debit | payment stays `pending`; the reconciler asks the node and settles it |
| Same idempotency key again, even at the same instant | never pays twice: the stored result, a re-fetch with the stored token, or `payment_pending` |
| Same idempotency key for a different URL | `idempotency_conflict`, nothing paid |
| Seller still refuses after we paid (402 again, 5xx, down) | the error carries the macaroon and preimage: the agent has its proof, and a retry with the same key re-fetches without paying |
| Owner revokes the key between calls | refused before any debit |

After all of it, every ledger entry still sums to 0, and the lightning
account's balance is what our node actually paid out.

### Two keys, because one is not enough

A payment hash looks like the natural idempotency key: one invoice, one
payment. It is not enough, because **Aperture issues a fresh invoice on every
unpaid request**. An agent that times out and retries gets a new invoice with
a new hash, and a hash-keyed system would happily pay both.

So there are two layers:

- **The agent's `idempotency_key`** names the *purchase*. One row per
  `(api_key, idempotency_key)`, under a unique index. A retry finds that row
  before ever asking the seller for a new invoice, and answers from it.
  Two calls at the same instant race on the insert: one wins, the other lands
  on the existing row and never reaches the debit.
- **The payment hash** names the *invoice*. It keys the ledger transfers
  (`ln:<hash>`, `ln:<hash>:refund`), so a retried debit or refund can never
  move sats twice, and it is unique across payments, so one invoice cannot be
  charged to two purchases. LND itself refuses to pay a hash twice, the last
  line behind both.

### A separate, signed grant

Paying a friend and paying a stranger's API over Lightning are different
risks, so they are different permissions. An agent key can pay over Lightning
only if its owner ticked **May pay over Lightning** and set a Lightning daily
limit when making it, and the owner's wallet signs that limit along with the
rest of the grant. The server cannot add or raise it. The limit counts what
the key actually spent today: debits minus refunds, so a failed payment gives
its reservation back. And sellers must be on an allow-list
(`:l402_allowed_hosts`), so an agent cannot point the server at an internal
address or a seller nobody approved.

### The reconciler

The dangerous moment is after the debit and before an answer from the node:
the sats may or may not have left. Refunding then could give back sats that
were in fact paid; doing nothing would strand them. So that payment stays
`pending`, and `SatsLedger.Lightning.Reconciler`, a supervised GenServer,
settles it. Every 30 seconds it takes each payment nobody has touched for 60
seconds and asks the node by payment hash: succeeded settles it with its fee,
failed or never started refunds it, no answer yet leaves it for next time.
Settling is safe to repeat and to race (the refund is keyed by the hash, and
the status is only written onto a row that is still open), so the request and
the reconciler can both try at once.

### The lightning account is a hot row

Every Lightning payment and every refund is a transfer to or from the one
`lightning` account, and a transfer locks both accounts' rows. So all
Lightning payments in the system queue on that one lock, the way deposits
queue on the external account. For a demo that is the right trade: one
account, one number that must equal what the node paid out, trivially
checked. At real volume it caps throughput at one Lightning ledger write at a
time.

The fix is to split it: N lightning accounts (say 16), each payment
picking one by its payment hash. Writes spread across N locks, the refund
finds the same account by the same hash, and "what the node paid out" becomes
the sum of N balances, still one query.

### Run it

The regtest network comes from
[agent-pays](https://github.com/LorenzoWynberg/agent-pays): bitcoind, three
LND nodes (alice is ours, bob routes, carol is the seller's) and Aperture on
`localhost:8081` in front of a small Go API (`/v1/snapshot` 100 sats,
`/v1/report` 500, `/v1/bulk` 250,000, more than alice's channel can carry).

```sh
git clone https://github.com/LorenzoWynberg/agent-pays ../agent-pays
(cd ../agent-pays && make up)        # needs Docker
demo/env.sh                          # writes demo/.env (AGENT_PAYS_DIR if not ../agent-pays)
source demo/.env
mix test --only e2e                  # the end-to-end test, against the live network
mix phx.server                       # then let Claude pay: demo/agent.md
```

`demo/.env` holds alice's REST URL, her TLS certificate and a **pay-only**
macaroon: it can decode and pay invoices and look up payments, nothing else.
LND's certificate is self-signed, so `SatsLedger.Lightning.LND` pins exactly
that certificate.

The end-to-end test (`test/e2e/l402_e2e_test.exs`, excluded from `mix test`)
pays the 100 sat snapshot, retries with the same key and pays nothing, checks
the agent paid amount + fee and the lightning account holds exactly that,
finds the payment in LND by hash, and sends the 250,000 sat `/v1/bulk`
payment to fail and be refunded in full, the ledger summing to 0 throughout.

Aperture rate-limits unpaid requests (ten challenges, then about one every
six minutes). If calls come back `rate_limited`, restart it from agent-pays:
`docker compose -p agent-pays -f network/docker-compose.yml restart aperture`.
