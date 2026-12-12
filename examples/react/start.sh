#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
export MIX_ENV=test
: "${PGUSER:=ashbatch_demo}" "${PGPASSWORD:=ashbatch_demo}" "${PGPORT:=55432}" "${ASHBATCH_TEST_DB:=ashbatch_spike_test_livebook}"
export PGUSER PGPASSWORD PGPORT ASHBATCH_TEST_DB
log=$(mktemp)
mix run examples/react/server.exs >"$log" 2>&1 &
pid=$!
trap 'kill "$pid" 2>/dev/null || true; rm -f "$log"' EXIT
for _ in $(seq 1 600); do
  if grep -q '^ASHBATCH_LIST_ID ' "$log"; then break; fi
  if ! kill -0 "$pid" 2>/dev/null; then cat "$log"; exit 1; fi
  sleep .25
done
VITE_LIST_ID=$(awk '/^ASHBATCH_LIST_ID / {print $2; exit}' "$log")
if [ -z "$VITE_LIST_ID" ]; then cat "$log"; exit 1; fi
export VITE_LIST_ID
cd examples/react
npm run dev
