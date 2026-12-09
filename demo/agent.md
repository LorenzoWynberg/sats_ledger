# Let Claude pay for an API over Lightning

Claude connects to sats_ledger over MCP with an agent key, and buys a BTC
snapshot from a seller behind Aperture on a regtest Lightning network. Every
sat it spends shows up on the live ledger as it happens. No real sats move:
the whole network is a private regtest chain.

## 1. The network

sats_ledger reuses the network from
[agent-pays](https://github.com/LorenzoWynberg/agent-pays): bitcoind, three LND
nodes in a line (alice, ours; bob, routing; carol, the seller's), and
Lightning Labs' Aperture on `localhost:8081` in front of a small Go API.

```sh
git clone https://github.com/LorenzoWynberg/agent-pays ../agent-pays
(cd ../agent-pays && make up)      # needs Docker
```

| Path | Price |
|---|---|
| `http://localhost:8081/v1/snapshot` | 100 sats |
| `http://localhost:8081/v1/report` | 500 sats |
| `http://localhost:8081/v1/bulk` | 250,000 sats: more than alice's channel can carry, so it always fails |

## 2. sats_ledger, pointed at alice

```sh
demo/env.sh                         # writes demo/.env from ../agent-pays (or AGENT_PAYS_DIR)
source demo/.env && mix phx.server  # http://localhost:4000
```

`demo/.env` holds alice's REST URL, her **pay-only** macaroon (it can decode
and pay invoices, nothing else) and her TLS certificate. Dev config already
allows `localhost:8081` as a seller.

## 3. A funded agent key with a Lightning grant

In the wallet at http://localhost:4000:

1. As an admin (`mix sats.admin you@example.com`), add sats to your account in
   the **Admin** tab, say 10,000.
2. In **Me**, create an agent key: a name, a daily limit, tick
   **May pay over Lightning** and set a Lightning daily limit (1,000 is plenty).
   Your wallet signs the grant. The key is shown once.
3. Open http://localhost:4000/ledger in another tab to watch.

## 4. Connect Claude

Claude Code, from anywhere:

```sh
claude mcp add --transport http sats-ledger http://localhost:4000/mcp \
  --header "Authorization: Bearer sk_..."
```

Or from this repository, where `.mcp.json` reads the key from the environment:

```sh
export SATS_LEDGER_KEY=sk_...
claude
```

Ask `/mcp` to confirm `sats-ledger` is connected; `pay_l402` should be in its
tools.

## 5. The prompt

> Check how much you can spend over Lightning. Then buy the BTC snapshot at
> http://localhost:8081/v1/snapshot, paying at most 200 sats, and tell me what
> it says and exactly what it cost, fee included. Then try
> http://localhost:8081/v1/bulk with a budget of 300,000 sats and tell me what
> happened to the money.

What to watch for:

- `my_account` shows the Lightning limit and what is left of it today.
- The snapshot: one `pay_l402` call, 100 sats plus a routing fee of a sat or
  so. On `/ledger` the Lightning panel shows the payment go from pending to
  succeeded, and the agent's balance drops by exactly amount + fee.
- Ask Claude to repeat the same call with the same `idempotency_key`: the data
  comes back, nothing new is paid.
- `/v1/bulk`: refused before anything moves if the budget or the Lightning
  limit is too small; with both large enough, the payment fails (no route big
  enough) and the whole reservation is refunded. The ledger still sums to 0.
