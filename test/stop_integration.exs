# Run with MIX_ENV=test against a separate, disposable PostgreSQL database.
alias AshBatch.Demo.{Server, Todo}

Server.boot()
:ok = Oban.pause_queue(AshBatchDemoOban, queue: :ash_batch)

opts = [actor: %{id: "alice", tenants: ["demo"]}, tenant: "demo"]
other = [actor: %{id: "bob", tenants: ["demo"]}, tenant: "demo"]
list = Ecto.UUID.generate()
refs = Enum.map(1..3, &Server.seed(list, &1, "Stop test #{&1}"))

{:ok, draft} = AshBatch.create(Todo, :delete, opts)
{:error, :not_submitted} = AshBatch.stop(draft, opts)
{:ok, 3} = AshBatch.add(draft, refs, opts)
{:ok, %{state: "running", pending: 3}} = AshBatch.submit(draft, opts)
{:error, :not_found} = AshBatch.stop(draft, other)
{:ok, %{state: "cancelled", skipped: 3, succeeded: 0}} = AshBatch.stop(draft, opts)
{:ok, %{state: "cancelled", skipped: 3}} = AshBatch.stop(draft, opts)

# Simulate a queued dispatch arriving after the stop transaction.
:ok = AshBatchSpike.Runner.dispatch(AshBatchDemoOban, draft.id)
{:ok, %{pending: 0, running: 0, skipped: 3, succeeded: 0}} = AshBatch.get(draft, opts)
{:ok, %{results: results}} = AshBatch.items(draft, opts)
3 = Enum.count(results, &(&1.state == "skipped" and &1.last_error_code == "stopped"))

for ref <- refs do
  {:ok, %Todo{}} = Ash.get(Todo, ref, opts)
end

IO.puts(
  "PASS: stopping before claims leaves all records intact, is idempotent, and rejects another actor"
)
