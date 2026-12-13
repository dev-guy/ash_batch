# AshBatch: When You Absolutely, Positively Have To Delete 500 Resources

By Terris Linenbach · [Originally published on Medium](https://medium.com/@terrislinenbach/ashbatch-when-you-absolutely-positively-need-to-delete-500-resources-bd5caf858be4)

- [Proof of concept](https://github.com/dev-guy/ash_batch#readme)
- [Demo](https://livebook-production-f7185801.up.railway.app/react-demo)

I would like to select, say, 500 records (OK, maybe 5) in a table, click **Delete**, and get on with it. If I close the browser and come back later, I want to know which records were deleted, which failed, and which are still waiting. If one couldn’t be deleted, I want the reason next to that record, not a generic “something went wrong,” and I want to be able to do something about it.

I want to see status in real time, with the ability to press the Big Red Stop button in case I change my mind.

I don’t care if the deletes happen sequentially or concurrently. I want it to be fast but mainly I want it to work. I want to know what’s happening and what happened.

Users can be annoying!

For many apps, the first implementation is a loop in React. Call the existing delete action for each selected record, show a progress bar, and collect errors as they come back. That works until the tab closes halfway through. The requests already sent may have run; the rest were never sent. The browser was keeping track of the difference, and now it’s gone.

A backend endpoint can move the loop off the client. The question is what happens after the endpoint returns, or after the server restarts. **AshBatch is a prototype for making the selection and its outcomes durable while reusing the Ash actions the app already has.**

## Save the selection, then run it

The app creates a draft batch for one resource and one action. It adds the records the user selected, one at a time or several at once. The app can use its own searches and filters to help people choose, but AshBatch receives explicit record references, not a query to run later. On submit, the membership is frozen. If someone adds another matching record while the batch is running, it won’t suddenly be deleted.

Here’s the proposed Elixir call site, using two already-loaded `Foo` records. The host opts `Foo`’s existing `:delete` action into batching once. There’s no separate `FooBatch` resource.

```elixir
# The host opts the resource action into batching once.
opts = [actor: current_user, tenant: current_tenant]

with {:ok, batch} <- AshBatch.create(MyApp.Foo, :delete, opts),
     {:ok, _change} <- AshBatch.add(batch, [foo_a, foo_b], opts) do
  AshBatch.submit(batch, opts)
end
```

Postgres stores the batch and each item’s progress. Oban runs the work in the background. For each item, the worker loads the record in the right tenant and runs the existing Ash action with normal authorization. There’s no transaction covering all 500 records. If one delete fails, the other 499 don’t have to roll back.

![Sequence from selecting items through saving their outcomes](https://raw.githubusercontent.com/dev-guy/ash_batch/7d0fe44cce3ddf60625cd2983f6e62c13299e679/docs/diagrams/images/02-delete-sequence.png)

## Keep enough to answer “What happened to Fred?”

I started by calling the membership a list of IDs, but that assumes too much. A resource might have a UUID, or it might identify a record by two fields together, such as a list ID and an item number. An Elixir caller should be able to pass a loaded record. A React caller should be able to work with the objects it already has and send just the key fields over RPC. Neither needs to serialize the whole record.

The worker needs the record’s full key. The person looking at the results may need something else. After deleting a to-do, the key alone won’t tell you that it was **Call Fred**, and you can’t join back to a row that’s gone. So the design separates the key from an optional snapshot of a few fields the app explicitly allows, such as a title or external reference. The key tells the worker what to act on. The snapshot tells you what it acted on.

![Batch item keys, snapshots, and results](https://raw.githubusercontent.com/dev-guy/ash_batch/7d0fe44cce3ddf60625cd2983f6e62c13299e679/docs/diagrams/images/03-records.png)

The progress API exposes a batch summary and a paginated list of items. You can poll to see how many succeeded, failed, are running, are still queued, or have an unknown outcome, then open just the failures to find out what went wrong. Push updates could make the UI feel quicker later; polling gives it a way to catch up after reconnecting.

## Sometimes the honest answer is “unknown”

Suppose a worker runs a delete and crashes before saving the result. A missing success response doesn’t tell you whether the delete happened. Running it again blindly is the wrong default.

For a local action that only writes to the same database, the spike has an opt-in mode that commits the mutation and its success record in the same transaction. That’s a small transaction for one item. For actions where the outcome can’t be recorded atomically, the spike distinguishes work that never started from work that started but has no confirmed result. The former can be picked up again. The latter stays `unknown` rather than being replayed automatically. An external call needs its own way to confirm what happened or safely deduplicate a retry.

![How AshBatch handles a crash](https://raw.githubusercontent.com/dev-guy/ash_batch/7d0fe44cce3ddf60625cd2983f6e62c13299e679/docs/diagrams/images/04-crash-recovery.png)

## What happens if the server dies?

In the demo, if the Elixir server restarts against the same PostgreSQL database, the batch picks up where it left off. Items still waiting can run, and completed deletes aren’t repeated. A worker may have claimed an item without starting the action; that item can be picked up after the claim expires. If the worker had started the action and no outcome was saved, the result is **Unknown**. AshBatch doesn’t try it again automatically.

The hosted React demo loses its browser session when the server restarts, so the page can’t reconnect to that old batch. The work and its results are still in PostgreSQL. To try the demo again after a restart, open a fresh sample list.

## Where AshBatch fits in the Ash ecosystem

**Start with Ash’s bulk actions.** If I need to delete 500 rows and I don’t need a saved job the user can come back to, I’d reach for [`Ash.bulk_destroy/4`](https://ash.hexdocs.pm/Ash.html#bulk_destroy/4). Ash can take a query or an enumerable, use atomic execution where the action and data layer support it, and return results or errors when requested. AshBatch isn’t a faster delete. It gives the selection a life beyond the request: a batch ID, a frozen list of records, and a result to come back to for each one.

**Use Reactor when the steps depend on each other.** [Reactor and its Ash integration](https://ash.hexdocs.pm/reactor.html), is a good fit for “create the account, grant access, then send the welcome email.” It expresses which steps depend on which outputs and supports compensation or undo where you define it. A batch of deletes is different: if record 37 can’t be deleted, I generally want record 38 to proceed, not for the system to undo the first 36.

**Use AshWorkflow when the process itself has a lifecycle.** [AshWorkflow](https://ash-workflow.hexdocs.pm/readme.html) is the closest overlap. It puts workflow state on an Ash resource and can combine human steps, Oban-backed jobs, waits, and deadlines. I’d reach for it if a deletion request needed approval before it could run. AshBatch focuses on what happens after approval: persist the exact selections, run one existing action per record, and keep the individual outcomes even after the originals are gone. A workflow could start a batch and wait for its result; the spike doesn’t wire those two together.

## What’s working today

[The POC](https://github.com/dev-guy/ash_batch) now has a resource DSL for opting existing actions into batching, generic Ash resources for the batch and its items, and a typed example that takes selected to-dos from AshTypescript through Oban to PostgreSQL. The example deletes two rows with composite keys, leaves an unselected row alone, and then reads back both deleted titles from the saved results.

![AshBatch architecture](https://raw.githubusercontent.com/dev-guy/ash_batch/7d0fe44cce3ddf60625cd2983f6e62c13299e679/docs/diagrams/images/01-architecture.png)

Refer to the “worker crash” and “PostgreSQL restart” tests. An item that hadn’t entered the action was picked up again. An action whose write had committed without an outcome stayed `unknown` and wasn’t run twice. This is a runnable prototype, not a published Ash package. Push updates and operator-driven reconciliation are still future work.

That’s the goal: pick the records, submit once, and come back later for an answer you can trust.
