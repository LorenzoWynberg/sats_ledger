#!/usr/bin/env bash
# Writes demo/.env: how sats_ledger reaches alice, our LND node on the
# agent-pays regtest network (https://github.com/LorenzoWynberg/agent-pays).
#
#   (cd ../agent-pays && make up)     # the network: bitcoind, alice, bob, carol, Aperture
#   demo/env.sh                       # this script
#   source demo/.env && mix phx.server
#
# AGENT_PAYS_DIR points at the agent-pays checkout (default: ../agent-pays,
# next to this repository). Regtest only: the credentials it reads belong to a
# private chain with no real sats.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
AGENT_PAYS_DIR="${AGENT_PAYS_DIR:-$ROOT/../agent-pays}"
CREDS="$AGENT_PAYS_DIR/network/creds"
MACAROON="$CREDS/alice-pay.macaroon"
CERT="$CREDS/alice-tls.cert"

for file in "$MACAROON" "$CERT"; do
  if [ ! -f "$file" ]; then
    echo "missing $file" >&2
    echo "run 'make up' in agent-pays first, or set AGENT_PAYS_DIR to its checkout" >&2
    exit 1
  fi
done

# alice-pay.macaroon may only pay and decode (GetInfo, DecodePayReq,
# SendPaymentV2, TrackPaymentV2, ...): it cannot open channels or move
# on-chain funds. LND's REST API takes it as hex in a header.
MACAROON_HEX="$(od -An -v -tx1 "$MACAROON" | tr -d ' \n')"
CERT_PATH="$(cd "$(dirname "$CERT")" && pwd)/$(basename "$CERT")"

# printf %q quotes each value, so a path with spaces survives `source`.
{
  echo "# Written by demo/env.sh. Regtest only; not committed."
  printf 'export LND_REST_URL=%q\n' "https://localhost:8180"
  printf 'export LND_MACAROON_HEX=%q\n' "$MACAROON_HEX"
  printf 'export LND_TLS_CERT=%q\n' "$CERT_PATH"
} > "$ROOT/demo/.env"

echo "wrote demo/.env (alice at https://localhost:8180, Aperture at http://localhost:8081)"
echo "next: source demo/.env && mix phx.server    or    source demo/.env && mix test --only e2e"
