import { todoBatches } from "./client.ts";
import { addToDeleteBatch } from "./ash_rpc.ts";

function assert(condition: unknown, explanation: string): asserts condition {
  if (!condition) throw new Error(explanation);
}

function data<T>(rpc: { success: true; data: T } | { success: false }): T {
  if (!rpc.success) throw new Error(JSON.stringify(rpc));
  return rpc.data;
}

declare const process: { argv: string[] };

const [endpoint, fixture] = process.argv.slice(2);
assert(endpoint && fixture, "Pass the local endpoint URL and fixture list UUID");

let observedPayload: { input?: { references?: Array<Record<string, unknown>> } } = {};
const transport = (user: string, tenant?: string) => ({
  customFetch: (path: RequestInfo | URL, init?: RequestInit) => {
    observedPayload = JSON.parse(String(init?.body));
    return fetch(new URL(String(path), endpoint), init);
  },
  headers: { authorization: `Bearer demo-${user}`, ...(tenant ? { "x-test-tenant": tenant } : {}) },
});
const client = todoBatches(transport("alice"));
const todos = data(await client.list()).filter((todo) => todo.listId === fixture);
assert(todos.length === 3, "Authorization should expose only Alice's three ToDos");
const fred = todos.find((todo) => todo.number === 1);
const report = todos.find((todo) => todo.number === 2);
const keep = todos.find((todo) => todo.number === 3);
assert(fred && report && keep, "Test selection missing");

const batch = data(await client.create());
const other = data(await client.create());
assert(batch.id !== other.id, "Drafts must be separate");
assert(data(await client.add(batch, [fred, report, keep])) === 3, "Must add three items");
assert(
  observedPayload.input?.references?.every(
    (entry: Record<string, unknown>) => Object.keys(entry).sort().join(",") === "listId,number",
  ),
  "Generated client must send both primary-key parts and no display fields",
);
assert(data(await client.add(batch, [fred])) === 0, "Adding twice must deduplicate");
assert(data(await client.remove(batch, [keep])) === 1, "Must remove explicit selection from draft");
assert(!((await client.items(batch, undefined, "not-a-keyset")).success), "Reject invalid cursor");
const draftProgress = data(await client.progress(batch));
assert(draftProgress.pending === 2, "Two frozen selections expected: " + JSON.stringify(draftProgress));
assert(data(await client.progress(other)).total === 0, "Other batch must remain unchanged");
assert(!((await todoBatches(transport("bob")).progress(batch)).success), "Another owner must not read progress");
assert(!((await todoBatches(transport("bob")).items(batch)).success), "Another owner must not read items");
assert(!((await todoBatches(transport("bob")).submit(batch)).success), "Another owner must not submit");
assert(!((await todoBatches(transport("alice", "other")).progress(batch)).success), "Wrong tenant must not read");

const injection = await addToDeleteBatch({
  ...transport("alice"),
  input: { batchId: batch.id, references: [{ ...keep, number: 4 }] },
});
assert(!injection.success, "Unowned target must not be enrolled");

data(await client.submit(batch));
assert(!((await client.add(batch, [keep])).success), "Membership must not change after submit");
assert(!((await client.submit(batch)).success), "A second submission must not enqueue work");

let progress = data(await client.progress(batch));
const deadline = Date.now() + 15_000;
while (progress.state === "running" && Date.now() < deadline) {
  await new Promise((resolve) => setTimeout(resolve, 100));
  progress = data(await client.progress(batch));
}
assert(progress.state === "completed" && progress.total === 2 &&
       progress.succeeded === 2 && progress.failed === 0 && progress.unknown === 0 &&
       progress.pending === 0 && progress.running === 0, JSON.stringify(progress));
const after = data(await client.list()).filter((todo) => todo.listId === fixture);
assert(after.length === 1 && after[0]?.number === 3, "Only the selected rows should be deleted");

const first = data(await client.items(batch, "succeeded", undefined, 1));
assert(first.items.length === 1 && first.after, "First page must return a cursor");
const second = data(await client.items(batch, "succeeded", first.after, 1));
assert(second.items.length === 1 && !second.after, "Second page must finish pagination");
const entries = [...first.items, ...second.items];
assert(entries.map((item) => item.snapshot?.title).sort().join(",") === "Call Fred,File the report",
       JSON.stringify(entries));
assert(entries.every((item) => Object.keys(item.snapshot ?? {}).join(",") === "title"), "Persist only approved snapshot fields");
assert(entries.every((item) => item.state === "succeeded" && item.resourceKey?.list_id === fixture),
       "Composite references must survive deletion");
assert(data(await client.items(batch, "failed")).items.length === 0, "Failed filter must be empty");
console.log("PASS: generated AshTypescript client → HTTP → explicit composite references → Ash and Oban deletion → paginated durable titles");
