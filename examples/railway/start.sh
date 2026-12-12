#!/usr/bin/env bash
set -euo pipefail
: "${ASHBATCH_DATABASE_URL:?Use the dedicated private demo database reference}"
export PORT="${PORT:-8080}"
cd /opt/ashbatch
exec elixir -S mix run --no-compile --no-deps-check --no-halt examples/railway/boot.exs
