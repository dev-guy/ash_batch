import { useEffect, useState } from "react";
import { createRoot } from "react-dom/client";
import {
  addRandomTodos, addToDeleteBatch, createDeleteBatch, deleteBatchItems, deleteBatchProgress,
  listTodos, stopDeleteBatch, submitDeleteBatch
} from "../todos/ash_rpc";
import "./style.css";

type Todo = { listId: string; number: number; title: string };
type Counts = { state: string; total: number; pending: number; running: number; succeeded: number;
  failed: number; unknown: number; skipped: number; blocked: number };
type Outcome = { id: string; state: string; snapshot?: Record<string, unknown> | null; lastErrorCode?: string | null };
const metrics = [
  ["pending", "Waiting"], ["running", "Deleting"], ["succeeded", "Deleted"], ["failed", "Failed"],
  ["skipped", "Skipped"], ["unknown", "Unknown"], ["blocked", "Blocked"],
] as const;
const terminal = (state: string) => ["completed", "completed_with_errors", "cancelled"].includes(state);
const selectionKey = ({listId,number}: Todo) => listId + ":" + number;
const unwrap = <T,>(result: {success:true;data:T} | {success:false;errors:unknown}) => {
  if (result.success) return result.data;
  throw new Error("AshBatch could not complete that request.");
};
const message = (e: unknown) => e instanceof Error ? e.message : "Request failed";

function App() {
  const [todos, setTodos] = useState<Todo[]>([]);
  const [selected, setSelected] = useState<Set<string>>(new Set());
  const [batchId, setBatchId] = useState<string>();
  const [counts, setCounts] = useState<Counts>();
  const [outcomes, setOutcomes] = useState<Outcome[]>([]);
  const [error, setError] = useState("");
  const [listId, setListId] = useState<string | undefined>(import.meta.env.VITE_LIST_ID);
  const [restoring, setRestoring] = useState(!import.meta.env.VITE_LIST_ID);
  const [restoreFailed, setRestoreFailed] = useState(false);
  const [deleteConcurrency, setDeleteConcurrency] = useState<number | undefined>(
    import.meta.env.VITE_LIST_ID ? 1 : undefined);
  const [loading, setLoading] = useState(!!import.meta.env.VITE_LIST_ID);
  const [submitting, setSubmitting] = useState(false);
  const [adding, setAdding] = useState<5 | 100>();
  const [additionNotice, setAdditionNotice] = useState("");
  const [stopPending, setStopPending] = useState(false);
  const [stopSent, setStopSent] = useState(false);
  const active = !!batchId && (!counts || !terminal(counts.state));

  async function readTodos() {
    const current = unwrap(await listTodos({ fields:["listId","number","title"], sort:"number",
      filter:{listId:{eq:listId}} }));
    setTodos(current);
    return current;
  }

  useEffect(() => {
    if (!listId) return;
    setLoading(true);
    void readTodos().catch(e=>setError(message(e))).finally(()=>setLoading(false));
  }, [listId]);

  async function restoreSession() {
    setRestoring(true);
    setRestoreFailed(false);
    setError("");
    try {
      const r = await fetch("/react-demo/session", {cache: "no-store"});
      if (!r.ok) throw new Error("Could not reconnect to the demo.");
      const data = await r.json();
      if (Number.isInteger(data.deleteConcurrency) && data.deleteConcurrency > 0) {
        setDeleteConcurrency(data.deleteConcurrency);
      }
      if (typeof data.listId === "string") {
        // Keep mutations locked until both the list and the recovered batch are loaded.
        setLoading(true);
        setListId(data.listId);
        if (typeof data.batchId === "string") setBatchId(data.batchId);
      }
    } catch (e) {
      setRestoreFailed(true);
      setError(message(e));
    } finally {
      setRestoring(false);
    }
  }

  useEffect(() => {
    if (!import.meta.env.VITE_LIST_ID) void restoreSession();
  }, []);

  async function openSample() {
    setLoading(true); setError("");
    try {
      const r = await fetch("/react-demo/session", {method:"POST"});
      const data = await r.json();
      if (!r.ok || typeof data.listId !== "string") throw new Error(data.error ?? "Could not open a sample list.");
      setListId(data.listId);
    } catch (e) { setError(message(e)); setLoading(false); }
  }

  useEffect(() => {
    if (!batchId) return;
    const input = {batchId};
    let gone = false;
    let timer: ReturnType<typeof setTimeout>;
    let pollDelay = 750;
    async function poll() {
      let done = false;
      try {
        const next = unwrap(await deleteBatchProgress({input,
          fields:["state","total","pending","running","succeeded","failed","unknown","skipped","blocked"]}));
        const complete = terminal(next.state);
        const preview = next.total > 120 && !complete;
        pollDelay = next.total > 120 ? 2000 : 750;
        const rows: Outcome[] = [];
        let after: string | undefined;
        do {
          const page = unwrap(await deleteBatchItems({input:{...input,limit:100,after},
            fields:["after",{items:["id","state","snapshot","lastErrorCode"]}]}));
          rows.push(...page.items);
          after = page.after ?? undefined;
        } while (after && !gone && !preview);
        if (gone) return;
        if (complete) { await readTodos(); done = true; }
        if (gone) return;
        setOutcomes(rows);
        setCounts(next);
        setError(prev => prev.startsWith("Could not refresh progress.") ? "" : prev);
      } catch {
        if (!gone) setError("Could not refresh progress. Retrying; the batch runs on the server.");
      } finally {
        if (!gone && !done) timer = setTimeout(poll, pollDelay);
      }
    }
    void poll();
    return () => { gone = true; clearTimeout(timer); };
  }, [batchId]);

  async function addTodos(requested: 5 | 100) {
    if (!listId || active || submitting || adding) return;
    setAdding(requested); setError(""); setAdditionNotice("");
    try {
      const count = unwrap(await addRandomTodos({input:{listId,count:requested}}));
      const current = await readTodos();
      if (count === 0) {
        setAdditionNotice(current.length >= 500
          ? "The list is full (500 to-dos). Delete some to make room."
          : "This sample has reached its 1,000-to-do lifetime limit.");
      } else {
        const added = count === 1 ? "Added 1 new to-do." : "Added " + count + " new to-dos.";
        setAdditionNotice(count < requested ? added + " That’s all that fits right now." : added);
      }
    } catch (e) { setError(message(e)); }
    finally { setAdding(undefined); }
  }

  async function start() {
    if (active || submitting || adding || !selected.size) return;
    setSubmitting(true); setError("");
    const references = todos.filter(t=>selected.has(selectionKey(t))).map(({listId,number})=>({listId,number}));
    try {
      const {id} = unwrap(await createDeleteBatch({fields:["id"]}));
      unwrap(await addToDeleteBatch({input:{batchId:id,references}}));
      unwrap(await submitDeleteBatch({input:{batchId:id},fields:["id"]}));
      setCounts(undefined); setOutcomes([]); setStopSent(false); setBatchId(id); setSelected(new Set());
    } catch (e) { setError(message(e)); }
    finally { setSubmitting(false); }
  }

  async function stop() {
    if (!batchId || stopPending || stopSent || !active) return;
    setStopPending(true); setError("");
    try {
      unwrap(await stopDeleteBatch({input:{batchId},fields:["id"]}));
      setStopSent(true);
    } catch(e) { setError(message(e)); }
    finally { setStopPending(false); }
  }

  const locked = restoring || loading || active || submitting || adding !== undefined;
  const allSelected = todos.length > 0 && todos.every(t=>selected.has(selectionKey(t)));
  const settled = counts ? counts.total - counts.pending - counts.running : 0;
  const headline = !counts ? "Loading batch progress…" : counts.state === "cancelled" ? "Batch stopped"
    : counts.state === "paused" ? "Stopping · letting in-flight work finish"
    : counts.state === "completed_with_errors" ? "Finished with issues"
    : counts.state === "completed" ? "Batch complete" : "Deleting to-dos";
  return <main>
    <header><p className="eyebrow">ASHBATCH · INTERACTIVE DEMO</p><h1>Delete a batch of to-dos</h1>
    <p>Select the to-dos you want to delete. Ash runs the real delete action in the background and keeps a result for each one.</p>
    <nav className="project-links" aria-label="About AshBatch">
      <a href="https://github.com/dev-guy/ash_batch" target="_blank" rel="noopener noreferrer">GitHub repository</a>
      <a href={import.meta.env.BASE_URL + "ashbatch-article.md"} target="_blank" rel="noopener noreferrer">Read the article (Markdown)</a>
    </nav></header>
    {error && <p role="alert" className="error">{error}</p>}
    <div className="panels">
      <section aria-labelledby="todo-heading"><h2 id="todo-heading">To-do list</h2>
      {listId && <div className="buttons">
        <button type="button" className="secondary" disabled={locked || !todos.length}
          onClick={()=>setSelected(allSelected ? new Set() : new Set(todos.map(selectionKey)))}>
          {allSelected ? "Clear selection" : "Select all"}
        </button>
        <button type="button" disabled={locked || !selected.size} onClick={()=>void start()}>{submitting ? "Submitting…" : selected.size ? "Delete ("+selected.size+")" : "Delete"}</button>
        <button type="button" className="secondary" disabled={locked} onClick={()=>void addTodos(5)}>{adding === 5 ? "Adding…" : "Add random to-dos"}</button>
        <button type="button" className="secondary" disabled={locked} onClick={()=>void addTodos(100)}>{adding === 100 ? "Adding…" : "Add 100 random to-dos"}</button>
        <button type="button" className="secondary" disabled={!active || !counts || counts.state === "paused" || stopPending || stopSent} onClick={()=>void stop()}>{stopPending ? "Stopping…" : "Stop"}</button>
      </div>}
      {restoring ? <p role="status">Reconnecting to the demo…</p> : restoreFailed ?
        <button type="button" onClick={()=>void restoreSession()}>Retry connection</button> : loading ? <p>Loading to-dos…</p> : !listId ? <button type="button" disabled={locked} onClick={()=>void openSample()}>Open sample list</button> : !todos.length ? <p>No to-dos left in this sample.</p> :
      <fieldset className="todo-list" disabled={locked}><legend className="sr-only">Select to-dos to delete</legend>
      {todos.map(todo=><label className="todo" key={selectionKey(todo)}><input type="checkbox" checked={selected.has(selectionKey(todo))}
        onChange={e=>{const next=new Set(selected); if(e.target.checked) next.add(selectionKey(todo)); else next.delete(selectionKey(todo)); setSelected(next);}}/>
        {todo.title}</label>)}</fieldset>}
      {additionNotice && <p role="status" className="hint">{additionNotice}</p>}
      <p className="hint">Stop skips items still waiting. Work already picked up may finish; completed deletes aren’t undone.</p></section>
      <section aria-labelledby="batch-heading"><h2 id="batch-heading">Batch progress</h2>
        {deleteConcurrency !== undefined && <p className="hint">
          Delete concurrency: {deleteConcurrency}. It can be configured on the server, not in the browser app.
        </p>}
        {!batchId ? <p className="hint">{restoring ? "Checking for an existing batch…" : "Start a batch to see progress and per-item results here."}</p> : <>
        <p role="status" className="headline">{headline}</p>
        {counts && <><progress aria-label="Items settled" value={settled} max={counts.total || 1}/>
        <p className="hint">{settled} of {counts.total} settled</p>
        <dl className="counts">{metrics.map(([key,label])=><div key={key}><dt>{label}</dt><dd>{counts[key]}</dd></div>)}</dl></>}
        {active && counts && counts.total > 120 && <p className="hint">Showing 100 items during processing. All results appear when the batch settles.</p>}
        <ul className="outcomes">{outcomes.map(row=><li key={row.id}><span>{String(row.snapshot?.title ?? "To-do")}</span>
          <strong>{({succeeded:"Deleted",leased:"Deleting",pending:"Waiting",skipped:"Skipped",failed:"Failed",unknown:"Unknown",blocked:"Blocked"} as Record<string,string>)[row.state] ?? row.state}</strong></li>)}</ul>
        </>}
      </section>
    </div>
  </main>;
}
createRoot(document.getElementById("root")!).render(<App/>);
