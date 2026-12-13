[Elixir](https://medium.com/tag/elixir?source=post_page---header_tags--bd5caf858be4------------------------------------------)

[Ash Framework](https://medium.com/tag/ash-framework?source=post_page---header_tags--bd5caf858be4------------------------------------------)

AshBatch: When You Absolutely, Positively Have to Delete (or add) 500 Resources
===============================================================================

[![Terris Linenbach](https://miro.medium.com/v2/resize:fill:64:64/1*9npsa2Lkgw1UClbgJqAAAQ.jpeg)](https://medium.com/?source=post_page---byline--bd5caf858be4------------------------------------------)

[Terris Linenbach](https://medium.com/?source=post_page---byline--bd5caf858be4------------------------------------------)

6 min read

·

1 day ago

[nameless link](https://medium.com/m/signin?actionUrl=https%3A%2F%2Fmedium.com%2F_%2Fvote%2Fp%2Fbd5caf858be4&operation=register&redirect=https%3A%2F%2Fterrislinenbach.medium.com%2Fashbatch-when-you-absolutely-positively-need-to-delete-500-resources-bd5caf858be4&user=Terris+Linenbach&userId=9f0a082d601b&source=---header_actions--bd5caf858be4---------------------clap_footer---------------------)

--

[nameless link](https://medium.com/m/signin?actionUrl=https%3A%2F%2Fmedium.com%2F_%2Frepost%2Fp%2Fbd5caf858be4&operation=register&redirect=https%3A%2F%2Fterrislinenbach.medium.com%2Fashbatch-when-you-absolutely-positively-need-to-delete-500-resources-bd5caf858be4&user=Terris+Linenbach&userId=9f0a082d601b&source=---header_actions--bd5caf858be4---------------------repost_header---------------------)

[nameless link](https://medium.com/m/signin?actionUrl=https%3A%2F%2Fmedium.com%2F_%2Fbookmark%2Fp%2Fbd5caf858be4&operation=register&redirect=https%3A%2F%2Fterrislinenbach.medium.com%2Fashbatch-when-you-absolutely-positively-need-to-delete-500-resources-bd5caf858be4&source=---header_actions--bd5caf858be4---------------------bookmark_footer---------------------)

Listen

Share

*   [GitHub](https://github.com/dev-guy/ash_batch)
*   [Demo](https://livebook-production-f7185801.up.railway.app/react-demo)
*   [Ash Framework](https://medium.com/@terrislinenbach/ashbatch-when-you-absolutely-positively-need-to-delete-500-resources-bd5caf858be4)

**Requirements**
----------------

I would like to select, say, 500 items (OK, maybe 5) in a table, click **Delete**, and get on with it. If I close the browser and come back later, I want to know which records were deleted, which failed, and which are still waiting. If one couldn’t be deleted, I want the reason, not a generic “something went wrong” message, and I want to be able to do something about it.

I want to see status in real time, with the ability to press the Big Red Stop button in case I change my mind.

I don’t care if the deletes happen seqentially or concurrently. I want it to be fast but mainly I want it to work. I want to know what’s happening and what happened.

Users can be annoying!

![captionless image](https://miro.medium.com/v2/resize:fit:1400/format:webp/1*MkStGFUee5Bd4OSWgLcMmw@2x.jpeg)

**Doing it the wrong way, again and again**

For most apps, the first implementation is a loop in browser-side JavaScript that calls the REST delete endpoint for each selected record, shows a progress bar or just a spinner, and collect errors as they come back.

This works until the browser is closed halfway through. The requests already sent may have run; the rest were never sent. The browser was keeping track of the difference, and now it’s gone.

**Stopping the madness**

Instead, a backend process can move the loop off the client. The hard part is what happens after the endpoint returns, or after the server restarts.

**AshBatch is a prototype for durable batches that track selections and per-item outcomes. It uses domain specific Ash resources and actions.**

Save the selection, then run it
-------------------------------

The demo app creates a draft batch for one resource and one action. It adds the items the user selected, one at a time or several at once. The app can use its own searches and filters to help people choose, but AshBatch receives explicit record references (uuid or even composite keys). On submit, the membership is frozen. If someone adds an item while the batch is running, it won’t be processed.

Here’s the proposed Elixir call site, using two already-loaded `Foo` records. The host opts `Foo`’s existing `:delete` action into batching once. There’s no separate `FooBatch` resource.

```
# The host opts the resource action into batching once.
opts = [actor: current_user, tenant: current_tenant]
 
with {:ok, batch} <- AshBatch.create(MyApp.Foo, :delete, opts),
     {:ok, _change} <- AshBatch.add(batch, [foo_a, foo_b], opts) do
  AshBatch.submit(batch, opts)
end
```

Postgres stores the batch and each item’s progress. Oban runs the work in the background. For each item, the worker loads the record in the right tenant and runs the existing Ash action with normal authorization. There’s no transaction covering all 500 records. If one delete fails, the other 499 don’t have to roll back.

![captionless image](https://miro.medium.com/v2/resize:fit:1400/format:webp/1*DKhvJ6mvj8MV70HJCzh2RA.png)

Keep enough to answer “What happened to Fred?”
----------------------------------------------

I started by calling the membership a list of IDs, but that assumes too much. A resource might have a UUID, or it might identify a record by two fields together, such as a list ID and an item number. An Elixir caller should be able to pass a loaded record. A React caller should be able to work with the objects it already has and send just the key fields over RPC. Neither needs to serialize the whole record.

The worker needs the record’s full key. The person looking at the results may need something else. After deleting a to-do, the key alone won’t tell you that it was **Call Fred**, and you can’t join back to a row that’s gone. So the design separates the key from an optional snapshot of a few fields the app explicitly allows, such as a title or external reference. The key tells the worker what to act on. The snapshot tells you what it acted on.

![captionless image](https://miro.medium.com/v2/resize:fit:1400/format:webp/1*0YY1bXSzkVpHktMjP07nFg.png)

The progress API exposes a batch summary and a paginated list of items. You can poll to see how many succeeded, failed, are running, are still queued, or have an unknown outcome, then open just the failures to find out what went wrong. Push updates could make the UI feel quicker later; polling gives it a way to catch up after reconnecting.

Sometimes the honest answer is “unknown”
----------------------------------------

Suppose a worker runs a delete and crashes before saving the result. A missing success response doesn’t tell you whether the delete happened. Running it again blindly is the wrong default.

For a local action that only writes to the same database, the spike has an opt-in mode that commits the mutation and its success record in the same transaction. That’s a small transaction for one item. For actions where the outcome can’t be recorded atomically, the spike distinguishes work that never started from work that started but has no confirmed result. The former can be picked up again. The latter stays `unknown` rather than being replayed automatically. An external call needs its own way to confirm what happened or safely deduplicate a retry.

![captionless image](https://miro.medium.com/v2/resize:fit:1400/format:webp/1*CmR8sN7mjQG2-MI3pK1hhg.png)

What happens if the server dies?
--------------------------------

In the demo, if the Elixir server restarts against the same PostgreSQL database, the batch picks up where it left off. Items still waiting can run, and completed deletes aren’t repeated. A worker may have claimed an item without starting the action; that item can be picked up after the claim expires. If the worker had started the action and no outcome was saved, the result is **Unknown**. AshBatch doesn’t try it again automatically.

The hosted React demo loses its browser session when the server restarts, so the page can’t reconnect to that old batch. The work and its results are still in PostgreSQL. To try the demo again after a restart, open a fresh sample list

Where AshBatch fits in the Ash ecosystem
----------------------------------------

**Let’s with Ash’s bulk actions.** If I need to delete 500 rows and I don’t need a saved job the user can come back to, I’d reach for `[Ash.bulk_destroy/4](https://ash.hexdocs.pm/Ash.html#bulk_destroy/4)`. Ash can take a query or an enumerable, use atomic execution where the action and data layer support it, and return results or errors when requested. AshBatch isn’t a faster delete. It gives the selection a life beyond the request: a batch ID, a frozen list of records, and a result to come back to for each one.

**Use Reactor when the steps depend on each other.** [Reactor, with](https://ash.hexdocs.pm/reactor.html) `[Ash.Reactor](https://ash.hexdocs.pm/reactor.html)`, is a good fit for “create the account, grant access, then send the welcome email.” It expresses which steps depend on which outputs and supports compensation or undo where you define it. A batch of deletes is different: if record 37 can’t be deleted, I generally want record 38 to proceed, not for the system to undo the first 36.

**Use AshWorkflow when the process itself has a lifecycle.** [AshWorkflow](https://ash-workflow.hexdocs.pm/readme.html) is the closest overlap. It puts workflow state on an Ash resource and can combine human steps, Oban-backed jobs, waits, and deadlines. I’d reach for it if a deletion request needed approval before it could run. AshBatch focuses on what happens after approval: persist the exact selections, run one existing action per record, and keep the individual outcomes even after the originals are gone. A workflow could start a batch and wait for its result; the spike doesn’t wire those two together.

What’s working today
--------------------

[The POC](https://github.com/dev-guy/ash_batch) provides a DSL for opting existing Ash resources and actions into batching. It adds generic resources that define a batch, its items, and the actions that can be performed.

[A React demo](https://livebook-production-f7185801.up.railway.app/react-demo) allows users to deletes selected to-dos via [AshTypescript](https://ash-typescript.hexdocs.pm/readme.html). [Another web example](https://livebook-production-f7185801.up.railway.app/try-ashbatch) deletes two rows with composite keys, leaves one unselected, and then outputs the deleted titles from the saved results. [A Livebook](https://github.com/dev-guy/ash_batch/tree/main/examples/livebook) is also available.

![captionless image](https://miro.medium.com/v2/resize:fit:1400/format:webp/1*DMbkeYWi6Le504_AGanBCg.png)

For unit tests, refer to the “worker crash” and “PostgreSQL restart” tests. An item that hadn’t entered the action was picked up again. An action whose write had committed without an outcome stayed `unknown` and wasn’t run twice.

Push notifications and operator-driven reconciliation remain as future work.
