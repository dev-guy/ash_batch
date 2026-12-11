#!/usr/bin/env bash
# Pass ASHBATCH_TEST_DB, PGUSER, and optionally PGPORT and PGPASSWORD.
set -euo pipefail
cd "$(dirname "$0")/.."
export MIX_ENV=test
log=$(mktemp)
pid=""
cleanup() {
  if [ -n "$pid" ]; then
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
  fi
  rm -f "$log"
}
trap cleanup EXIT

mix run test/rpc_demo.exs >"$log" 2>&1 &
pid=$!
for _ in $(seq 1 240); do
  if grep -q '^READY ' "$log"; then break; fi
  if ! kill -0 "$pid" 2>/dev/null; then cat "$log"; exit 1; fi
  sleep .25
done

ready=$(grep '^READY ' "$log") || { cat "$log"; exit 1; }
read -r _ port fixture <<<"$ready"
if ! node examples/todos/check.ts "http://127.0.0.1:$port" "$fixture"; then
  cat "$log"
  exit 1
fi
grep '^PASS' "$log"
