# AshBatch + React

A local, disposable demo of selecting actual records, submitting a durable delete
batch, polling its progress, and stopping it. React calls the checked-in generated
AshTypescript client in [`../todos/ash_rpc.ts`](../todos/ash_rpc.ts). The server uses
the existing Ash action and Oban dispatcher, not a simulated progress timer.

## Run locally

Requires Elixir 1.18+, Erlang/OTP compatible with your Elixir, Node 20.19+ or
22.12+, and PostgreSQL. From the repository root:

```sh
docker compose -f examples/livebook/compose.yaml up -d --wait
MIX_ENV=test mix deps.get
npm --prefix examples/react ci
bash examples/react/start.sh
```

Open **http://127.0.0.1:5173**. Select several to-dos and click **Delete items**.
Search by name to narrow the list without losing the items already selected.
The main list loads 25 matches at a time through AshTypescript using Ash
offset pagination, ordered by to-do number. Scroll near the end to fetch the
next 25, or press **Load more**. The browser retains at most three nearby
pages (75 unselected rows at most); scrolling back to an evicted page fetches
it again. Selections are stored separately, so evicted rows stay checked. **Select all loaded items** checks only the
rows already loaded in the current search, without clearing earlier selections.
**View selected items** scrolls through the checked records held in the browser.
Uncheck an item to remove it from that view, use **Clear all selections** to
empty it, or choose **Back to all to-dos** in the selected-items banner to return to your place. Selections
live in the open browser page; no batch is created until you click **Delete items**.
**Add random to-dos** adds up to five, and **Add 100 random to-dos** adds up to
100. A list holds 500 to-dos at a time; deleting some makes room for more.
Each sample can create up to 1,000 distinct to-dos, including its initial 12.
Deleted records are never restored. To see Stop in action, select at least six, wait for the first deletion, and click
**Stop**. It skips pending items. Anything already claimed may finish;
completed deletes are not rolled back. Skipped to-dos appear back in the list,
and the saved titles of deleted to-dos remain visible in the results.

The demo runs one worker and adds a short pause to each sample action so the
real progress transitions are visible. Restart the example for a fresh list.
For a disposable database you provide yourself, set `ASHBATCH_TEST_DB` (must
begin with `ashbatch_spike_test`), `PGUSER`, `PGPASSWORD`, and `PGPORT`.
The starter defaults match the above Compose file.

This uses a **loopback-only** test RPC server and a fixed demo identity through
Vite's local proxy. Do not expose those processes. The separately configured
[public demo router](../railway/README.md) scopes each visitor to their own
synthetic sample and exposes only the RPC actions used by the screen.
`npm --prefix examples/react run build` checks TypeScript and bundles the frontend.

To regenerate the typed RPC client after action changes:

```sh
MIX_ENV=test mix ash_typescript.codegen
```

To verify the replenishment limit and scope against a disposable PostgreSQL
database, run `MIX_ENV=test mix run test/react_random_integration.exs`.
