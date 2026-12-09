# L402 agent wallet: design

Date: 2026-12-08. Status: approved by the owner 2026-12-08.

## Intent

sats_ledger becomes a small Lightning custodian for AI agents. An agent holding sats in the ledger can call a paid API that uses **L402** (HTTP 402 + a Lightning invoice): sats_ledger checks the agent's limits, records the payment in the ledger, pays over Lightning, retries with the receipt and hands the agent the data.

**Why:** a portfolio piece for the owner's job search. The audience is a hiring manager at **Lightning Labs** (whose role asks for demos of Lightning payments, L402-gated APIs and agentic workflows) and **River** (Elixir, a Bitcoin custodian, Lightning). What they should come away thinking: *this person gave a shit*: they understood Lightning deeply enough to handle the cases most demos skip.

## Goals

- An agent connected to sats_ledger's MCP server can call `pay_l402` on a URL and get the paid response, end to end, on a local regtest Lightning network.
- Every Lightning payment is in the ledger: the books still sum to 0, and the LiveView ledger page shows it as it happens.
- The hard cases are handled and tested (see "Failure cases").
- A reviewer can run it with one command and watch a 2–3 minute demo video.
- The README explains the why, like the existing one.

## Non-goals

- Mainnet, real sats, or any public deployment holding value. (A signet deployment may come later; not in this design.)
- Receiving Lightning payments into the ledger (deposits by invoice). Agents are funded by the existing admin deposit. Possible phase 2.
- Taproot Assets.
- A general Lightning wallet UI for people.
- Reimplementing L402's token format (macaroons) in Elixir: the paywall side uses Lightning Labs' **Aperture**.

## Anti-goals (failure even if it "works")

- Happy path only.
- Any amount as a float. Lightning amounts are millisats on the wire; the ledger stays in whole sats (see Amounts).
- Paying over Lightning without the ledger already recording it, or a ledger debit that can't be traced to a Lightning payment.
- Paying the same invoice twice.
- Code the owner can't explain in an interview: plain, idiomatic Elixir with comments on non-obvious choices (per AGENTS.md).

## Approaches considered

1. **sats_ledger sells behind L402** (a Phoenix paywall). Shows the seller side, but the interesting money problems are on the buyer side, and it means reimplementing macaroons in Elixir without a solid library.
2. **Aperture in front of an API, agent pays directly.** Shows Lightning Labs' tooling, but the proxy does the work; little of the owner in it.
3. **sats_ledger as a custodial Lightning wallet for agents, paying an Aperture-protected API. ← chosen** It mirrors River's business (custody, ledger, limits, idempotent payouts) and hits Lightning Labs' list (L402, agentic payments, Aperture). The failure cases live here.

## How it works

```
agent ──MCP pay_l402(url, max_sats)──▶ sats_ledger
   1. GET url                         ──▶ Aperture ─▶ 402 + macaroon + invoice
   2. decode invoice via LND: amount, payment hash, expiry
   3. checks: not expired, amount + fee budget ≤ max_sats, within daily limit
   4. ONE DB transaction: lightning_payments row (pending) + ledger transfer
      agent → lightning account for amount + fee budget
   5. pay via LND (our node) ──▶ routes through a middle node ──▶ seller's node
   6. on success: record preimage + actual fee; refund unused fee budget
      on failure: refund everything; on unknown: stay pending (reconciler)
   7. GET url with Authorization: L402 <macaroon>:<preimage> ──▶ data
   8. return the data to the agent
```

### Parts

- **LND client** (`SatsLedger.Lightning`): talks to our LND node over its REST API with `Req` (already a dependency; no new ones). Uses: decode a payment request, send a payment, look up a payment by hash. Node URL, macaroon and TLS cert come from config/env.
- **A `lightning` account kind.** Represents sats that left (or later entered) through our Lightning node. Like `external`, it may go negative / receive without friendship; unlike `external`, it's only touched by Lightning payments, so its balance should mirror what our node has paid out. The `kind` check constraint, `Account` checks and the friends check need to allow it. Created by the seeds, like the external account.
- **`lightning_payments` table:** one row per invoice we pay: payment hash (unique), invoice, amount (sats), fee budget (sats), actual fee (sats, when known), status (`pending` / `succeeded` / `failed`), preimage (when succeeded), the agent key, the debit transfer, and timestamps. The unique index on payment hash is the second line of defence against paying twice (LND itself refuses to pay a hash twice: the first).
- **Ledger transfers** (existing table, insert-only): the debit at step 4 and, if needed, a refund transfer lightning → agent at step 6. Idempotency keys derive from the payment hash (e.g. `ln:<hash>` for the debit, `ln:<hash>:refund` for the refund), so retries can never double-debit or double-refund.
- **Reconciler:** a small supervised process that, on start and every so often, looks up every `pending` payment in LND by hash and settles it (succeeded → fee and refund; failed → refund). This is what makes a crash or timeout mid-payment safe.
- **MCP tool `pay_l402`:** args `url`, `max_sats` (required: the most the agent will pay for this call) and `idempotency_key` (required, like `send`). Returns the response body (and status) plus what was paid and the payment's status. Runs as the API key's own account, under its daily limit.
  - *Idempotency (my call):* the payments row stores the agent key, the idempotency key, the URL, the macaroon and (once paid) the preimage; `(api_key_id, idempotency_key)` is unique. Aperture hands out a **new invoice on every unauthenticated request**, so the payment hash alone can't stop a retried call from paying twice: the agent's idempotency key does. A repeat call with the same key never pays again: if the payment is `pending` it returns that status; if it `succeeded` it re-fetches the URL with the stored token (so a retry after the API failed costs nothing); if it `failed` it returns the failure.
  - *Status (my call):* the same repeat call is how an agent learns the outcome of a `pending` payment; no separate status tool.
  - *Who sees a stored result (my call):* only the same agent key. The same payment hash turning up for a different key is refused as an error.
- **L402 client logic:** parse `WWW-Authenticate: L402 macaroon="…", invoice="…"` (also accept the older `LSAT` scheme), pay, retry with the header. Tokens are stored per payment (above), so a retry with the same idempotency key reuses them. Reusing one token across *different* calls is left to the builder (nice to have).
- **Lightning permission (owner's decision):** paying over Lightning needs its own signed grant on the agent key. When the owner creates an agent key in the wallet, they can tick "may pay over Lightning" and set a separate Lightning daily limit; the grant is signed with their wallet key like the existing daily limit (the signing message gains these fields). Existing keys can't pay over Lightning until granted. The friends-only rule for `send` is unchanged. Needs: a migration on `api_keys`, the signing message, the wallet's agent-key form, and refusal cases (`lightning_not_allowed`, `lightning_daily_limit_exceeded`). Whether the Lightning limit is separate from or inside the existing daily limit is left to the builder; separate is simpler to explain.
- **Which URLs (my call):** only hosts on a configured allow-list (in the demo, the Aperture host). This stops the server being pointed at internal addresses and stops payments to sellers nobody approved.
- **LiveView ledger page:** shows Lightning payments with status and fee, updating live (PubSub, as transfers do now).
- **Demo network:** `docker compose` with bitcoind (regtest), three LND nodes (ours, a routing node, the seller's), Aperture in front of a tiny paid API, and a setup script that funds nodes and opens channels. Polar may be used during development; the compose setup is the reviewer's path.
- **Paid demo API, in Go:** a tiny service behind Aperture (one or two endpoints), written in **Go** so Lightning Labs sees their language next to the Elixir custodian (the owner has shipped Go before: Room on Fire). Something plausible for an agent to buy, e.g. a "premium" BTC market snapshot as JSON; content is left to the builder.

### Amounts

The ledger is whole sats. Invoices for this demo must be whole-sat amounts; an invoice with a sub-sat (millisat) remainder is rejected before paying. Fees: LND reports millisats; the ledger records the fee rounded **up** to whole sats (the custodian never under-charges), and the fee budget is reserved up front so the agent's balance can't go negative after the fact.

### Fee budget

Reserved per payment: `max(10 sats, 1% of amount)` (left to tune). Sent to LND as the fee limit, so a route that costs more fails instead of overspending. `amount + fee budget` must fit within `max_sats` and the daily limit.

**Daily limit (my call):** counts what an agent key actually spends: debits minus refunds (refund transfers carry the same `api_key_id`, and the limit query subtracts them). While a payment is in flight its whole reservation counts; a failed payment gives its reservation back once refunded, and unused fee budget is given back on success. `my_account`'s `left_today` follows the same rule.

**Fee rounding (my call):** the payments row keeps LND's exact fee in millisats; the ledger records it rounded up. The reconciliation test asserts the lightning account's balance equals the sum of `amount + rounded fee` over succeeded payments, and reports the total rounding margin (at most 1 sat per payment) separately. No extra fee-revenue account.

## Failure cases (each needs a test)

| Case | Expected |
|---|---|
| Invoice already expired, or expires within a safety margin | refused before any debit |
| Amount + fee budget over `max_sats` | refused before any debit |
| Agent key has no Lightning grant | refused before any debit (`lightning_not_allowed`) |
| Over the agent's daily (Lightning) limit | refused before any debit |
| Not enough balance | refused before any debit |
| Invoice not whole sats | refused before any debit |
| No route / payment fails | full refund; row `failed` |
| Paid, but the response from LND is lost / sats_ledger crashes after debit | row stays `pending`; reconciler finds the outcome by hash and settles it |
| Agent calls `pay_l402` again for the same URL while one is in flight, or the same invoice comes back | never pays twice: unique payment hash + LND refusing a repeat; the second call gets the existing result or a clear "already in progress" |
| Paid, but the API then fails or returns an error with a valid token | the agent gets the error *and* the proof of payment (preimage), so it can retry the API without paying again |
| Seller returns a malformed 402 (no invoice, bad header) | clear error, nothing paid |
| After all of the above | all ledger entries still sum to 0; the lightning account's balance equals what the node paid out (a test asserts both) |

## Constraints

- Follow AGENTS.md and `.agents/rules/`: integer sats, no stored balances, `Req` for HTTP, **no new dependencies** unless this design asks for one (it doesn't), `mix precommit` clean, plain idiomatic Elixir with comments where OTP/locking choices are non-obvious.
- Unit tests must not need a running Lightning network: the LND client sits behind a behaviour with a test double. One end-to-end test (or script) runs against the compose network and is excluded from the default `mix test`.
- Regtest only.

## Decided

- Go for the paid demo API behind Aperture; Elixir for the custodian.
- Lightning spending needs its own signed grant on the agent key (option A).

- Approach 3: sats_ledger as the agents' custodian, paying an API behind Aperture.
- Regtest for development and demo; a demo video; no real sats, no production.
- Phoenix/Elixir for everything we write; Aperture (Go) used as-is for the paywall.

## Left to the builder

- Exact table and module names, the reconciler's interval, the fee-budget formula's numbers.
- What the paid demo API returns.
- Whether to cache L402 tokens for reuse.
- How the demo video is scripted (the flow above is the story).
