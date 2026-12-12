# AshBatch: Generic durable batch processing of Ash Resources

This is a POC, not a published package (yet!).

Keep one batch and item model across
resources. Each draft targets one existing Ash update or destroy action and gets
its own ID. It stores explicit selections, freezes membership on submit, and
reports individual outcomes after the request or target records are gone.

## Try AshBatch

- [Open the live React + AshTypescript demo](https://livebook-production-f7185801.up.railway.app/react-demo). Add random to-dos, select items to delete, watch the batch, or stop pending work.
- [Run the original one-click demo](https://livebook-production-f7185801.up.railway.app/try-ashbatch) (no password required; uses synthetic data).
- [Read the Medium article: AshBatch, When You Absolutely, Positively Need To Delete 500 Resources](https://medium.com/@terrislinenbach/ashbatch-when-you-absolutely-positively-need-to-delete-500-resources-bd5caf858be4).
- [Run the React and AshTypescript demo locally](examples/react/README.md).
- [Run the Livebook notebook locally](examples/livebook/README.md) to step through a batch deletion with synthetic to-dos.

**Stop semantics:** `AshBatch.stop/2` skips waiting items in a submitted batch.
Already claimed items can finish. A stopping batch reports `paused` while
claims drain and `cancelled` once they settle; committed actions aren’t undone.

## Configure a host app

1. Add `{:ash_batch_spike, path: "../ashbatch-finished-spike"}`. Copy and run the
   three ledger migrations in order in the host's **fixed PostgreSQL repo**.
   If upgrading the previous Oban spike, only the typed membership migration is
   new. The Oban instance must use the same fixed repo. Configure its standard
   migration, enable both queues, and keep Lifeline's rescue window above the
   one-minute dispatch timeout. Watch discarded or delayed jobs.
2. Add `AshBatch.Domain` to the host's configured Ash domains. Configure the batch
   repo before code generation, and list the domains that contain opted-in target
   resources. Implement `AshBatch.Identity`: identify the authenticated host actor
   and tenant, and reload them from trusted data at execution time, checking
   current membership. Never take either from the client's JSON.
3. Add `AshBatch.Extension` to each target resource's `extensions` and configure
   only the existing actions you want the worker to run. For example:

```elixir
# Inside MyApp.Foo:
ash_batch do
  action :delete, mode: :transactional, snapshot: [:title]
end

# Host config:
config :ash_batch_spike,
  repo: MyApp.Repo,
  oban: Oban,
  identity: MyApp.BatchIdentity,
  target_domains: [MyApp.Things]

config :my_app, Oban,
  repo: MyApp.Repo,
  queues: [ash_batch: 4, ash_batch_recovery: 2],
  lifeline: [rescue_after: {2, :minute}]
```

Use `:transactional` only when the action performs its entire mutation in the same
database transaction. Do not opt in actions that call an external service, spawn
tasks, write to other stores, or send irreversible notifications. The default
mode is conservative. The worker resolves declarations from configured domains,
never from a module name or action atom created from client input. Keep module
names, action names, and primary-key shapes stable for outstanding drafts and jobs.

The previous raw store and resolver remain for the regression fixture. For
upgrades with old jobs, drain them with the original binding first or provide an
explicit trusted compatibility resolver. A custom `:resolver` replaces the default;
don't use it to bypass the opt-in for new drafts. Do not mix old and new workers
across migrations.

## Elixir and TypeScript

```elixir
opts = [actor: current_user, tenant: current_tenant]

with {:ok, batch} <- AshBatch.create(MyApp.Foo, :delete, opts),
     {:ok, 2} <- AshBatch.add(batch, [foo_a, foo_b], opts),
     {:ok, batch} <- AshBatch.submit(batch, opts) do
  AshBatch.get(batch, opts)
end

# Poll later. Narrow the item view, without changing the membership.
AshBatch.items(batch_id, opts ++ [state: "failed", limit: 25])
```

`remove/3` works on a draft. Pass a list of loaded records, complete primary-key
maps, or `AshBatch.Reference.identity(name, field_map)` for a named identity
explicitly allowed in that action's `identities:` option. Named lookups are
resolved at selection time; the worker uses the stored full primary key and
rechecks authorization. Identity fields must be non-null attributes on an
unconditional identity. Key fields must round-trip through their Ash type to
JSON strings, integers, or booleans. Each edit accepts up to 500 references,
deduplicates aliases for the same primary key, and returns the number actually
added or removed. A failure to resolve any proposed addition changes nothing.
`create/3` also accepts a shared JSON `:input` map; Ash casts and validates action
inputs when it runs the existing action. Shared inputs are stored with the batch;
do not put credentials or secrets in them. No queries or filters select membership.

Use the same options on every call. The ledger reads are owner/tenant scoped.
`AshBatch.get/2` supplies counts; `AshBatch.items/2` supplies a keyset page and
accepts `:after` using the final item's keyset. Each item retains the exact key,
state, and a bounded, server-built snapshot of configured public nonsensitive
scalar fields. Forbidden and unloaded snapshot fields are omitted. Host apps
must decide what is appropriate to retain or display after deletion, including
data protection and purge policy. Error codes identify safe categories such as
`record_unavailable`, `invalid_input`, or `ash_action_error` rather than leaking
raw exception/authorization details.

For an RPC host, see [the ToDo resource](test/support/demo.ex) and
[generated-client wrapper](examples/todos/client.ts). The example uses
[AshTypescript](https://ash-typescript.hexdocs.pm/) to generate typed action
arguments and returns. A UI can pass selected ToDo objects to the wrapper;
only the list ID and item number go over RPC. Scope the endpoint to a trusted
actor and tenant, keep the resource-specific RPC adapter allowlisted, and never
export `record_outcome`. The demo's bearer headers are test fixtures, not auth.

## Recovery contract

- Draft freeze and the first Oban job commit together. A worker leases one item
  with `SKIP LOCKED` and schedules the watchdog and next dispatch atomically.
- A token-checked marker fences action execution. A stale claim that never
  started can be requeued at most twice. A lost claim that entered the action
  becomes `unknown`; it is not guessed as failed or replayed.
- The worker calls the private Ash `BatchItem.record_outcome` action. The token
  must still match, and the item and attempt updates commit together.
- In transactional mode, the target mutation and success record commit in the
  same PostgreSQL transaction. A returned action error rolls back that item
  before recording failure; a crash with no outcome remains conservative.
- Batches complete once there are no runnable or leased items; failed and unknown
  outcomes remain visible separately. No batch-wide transaction or guarantee of
  exactly-once external effects.

## Reproduce the checks

Tested with Elixir 1.19.5 / Erlang OTP 27, PostgreSQL 17.12, Node 24, Ash 3.40.0,
AshPostgres 2.16.0, Oban 2.24.2 and AshTypescript 0.19.3. Use empty disposable
databases named `ashbatch_spike_test_*`. The test-only policy solver needs a C
compiler. These commands assume PostgreSQL listening on localhost.

```sh
export MIX_ENV=test PGHOST=127.0.0.1 PGUSER=your_test_role PGPORT=5432
export ASHBATCH_TEST_DB=ashbatch_spike_test_rpc
createdb "$ASHBATCH_TEST_DB"
mix deps.get
mix ash_typescript.codegen
bash test/check_rpc.sh
npx --yes --package typescript@5.9.3 tsc -p examples/todos/tsconfig.json
```

The generated client drives a loopback HTTP server backed by real PostgreSQL
and Oban. It creates two drafts, adds then removes a selection, rejects access
from another owner or tenant, deletes only two composite-key ToDos, and polls
their saved titles across two result pages. The Elixir checks also cover an
authorized loaded record, a named composite identity, revocation after
selection, and an unauthorized attempt to write a worker outcome.

For the worker and restart checks, create separate empty databases:

```sh
export ASHBATCH_TEST_DB=ashbatch_spike_test_worker
createdb "$ASHBATCH_TEST_DB"
mix run --no-start test/worker_integration.exs

export ASHBATCH_TEST_DB=ashbatch_spike_test_restart
createdb "$ASHBATCH_TEST_DB"
ASHBATCH_PHASE=seed_crash mix run --no-start test/worker_integration.exs
# Exit 32 is intentional. Restart your dedicated test PostgreSQL instance here.
ASHBATCH_PHASE=verify_restart mix run --no-start test/worker_integration.exs
```

Run `MIX_ENV=test mix run test/stop_integration.exs` against another disposable
database to verify the stopped-item ledger and actor scoping. Also see the
original storage-level `test/verify.exs` and `test/restart.exs`.
Push updates, interruption or rollback of in-flight work, operator retry/reconciliation, bulk execution
optimization, create/read/generic targets, and distributed or multi-repo
execution are not part of this prototype. See [the blog post](BLOG.md) for the
comparison with Ash bulk actions, Reactor and AshWorkflow.
