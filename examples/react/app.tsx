import { useEffect, useLayoutEffect, useRef, useState } from "react";
import { createRoot } from "react-dom/client";
import {
  addRandomTodos, addToDeleteBatch, createDeleteBatch, deleteBatchItems, deleteBatchProgress,
  stopDeleteBatch, submitDeleteBatch
} from "../todos/ash_rpc";
import { PAGE_SIZE, type Todo } from "./todo_page";
import { TODO_ROW_HEIGHT, useTodoFeed } from "./use_todo_feed";
import "./style.css";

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
  const [reload, setReload] = useState(0);
  const [selected, setSelected] = useState<Map<string, Todo>>(new Map());
  const [selectedOnly, setSelectedOnly] = useState(false);
  const [selectedLimit, setSelectedLimit] = useState(PAGE_SIZE);
  const [firstRow, setFirstRow] = useState(0);
  const scrollBox = useRef<HTMLDivElement>(null);
  const sentinel = useRef<HTMLDivElement>(null);
  const allScrollTop = useRef(0);
  const [allSearch, setAllSearch] = useState("");
  const [selectedSearch, setSelectedSearch] = useState("");
  const [batchId, setBatchId] = useState<string>();
  const [counts, setCounts] = useState<Counts>();
  const [outcomes, setOutcomes] = useState<Outcome[]>([]);
  const [error, setError] = useState("");
  const [listId, setListId] = useState<string | undefined>(import.meta.env.VITE_LIST_ID);
  const [restoring, setRestoring] = useState(!import.meta.env.VITE_LIST_ID);
  const [restoreFailed, setRestoreFailed] = useState(false);
  const [deleteConcurrency, setDeleteConcurrency] = useState<number | undefined>(
    import.meta.env.VITE_LIST_ID ? 1 : undefined);
  const [submitting, setSubmitting] = useState(false);
  const [adding, setAdding] = useState<5 | 100>();
  const [additionNotice, setAdditionNotice] = useState("");
  const [stopPending, setStopPending] = useState(false);
  const [stopSent, setStopSent] = useState(false);
  const active = !!batchId && (!counts || !terminal(counts.state));

  const feed = useTodoFeed(listId, allSearch.trim(), reload, firstRow);

  function refreshTodos() {
    allScrollTop.current = 0;
    if (scrollBox.current) scrollBox.current.scrollTop = 0;
    setFirstRow(0);
    setReload(previous => previous + 1);
  }

  async function restoreSession() {
    setRestoring(true);
    setRestoreFailed(false);
    setError("");
    try {
      const r = await fetch("/react-demo/session", {cache: "no-store"});
      if (!r.ok) throw new Error("Could not reconnect to the demo.");
      let data = await r.json();
      if (Number.isInteger(data.deleteConcurrency) && data.deleteConcurrency > 0) {
        setDeleteConcurrency(data.deleteConcurrency);
      }
      if (data.listId === null) {
        const opened = await fetch("/react-demo/session", {method:"POST"});
        data = await opened.json();
        if (!opened.ok) throw new Error(data.error ?? "Could not load the to-do list.");
      }
      if (typeof data.listId !== "string") throw new Error("Could not load the to-do list.");
      // Keep mutations locked until both the list and the recovered batch are loaded.
      setListId(data.listId);
      if (typeof data.batchId === "string") setBatchId(data.batchId);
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
        if (complete) { refreshTodos(); done = true; }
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
      refreshTodos();
      if (count === 0) {
        setAdditionNotice("This sample reached its 500-item list limit or 1,000-item lifetime limit.");
      } else {
        const added = count === 1 ? "Added 1 new to-do." : "Added " + count + " new to-dos.";
        setAdditionNotice(count < requested ? added + " That’s all that fits right now." : added);
      }
    } catch (e) { setError(message(e)); }
    finally { setAdding(undefined); }
  }

  async function start() {
    if (active || submitting || adding || !selected.size) return;
    const references = [...selected.values()].map(({listId,number})=>({listId,number}));
    if (!references.length) return;
    setSubmitting(true); setError("");
    try {
      const {id} = unwrap(await createDeleteBatch({fields:["id"]}));
      unwrap(await addToDeleteBatch({input:{batchId:id,references}}));
      unwrap(await submitDeleteBatch({input:{batchId:id},fields:["id"]}));
      setCounts(undefined); setOutcomes([]); setStopSent(false); setBatchId(id); setSelected(new Map()); setSelectedOnly(false);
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

  const busy = active || submitting || adding !== undefined;
  const locked = restoring || (!selectedOnly && !feed.loaded) || busy;
  const search = selectedOnly ? selectedSearch : allSearch;
  const matchingSelected = [...selected.values()]
    .filter(todo => todo.title.toLocaleLowerCase().includes(selectedSearch.trim().toLocaleLowerCase()))
    .sort((left, right) => left.number - right.number);
  const total = selectedOnly ? matchingSelected.length : feed.total;
  const visible = selectedOnly ? matchingSelected.slice(0, selectedLimit) : feed.rows;
  const hasMoreSelected = selectedOnly && matchingSelected.length > selectedLimit;
  const canLoadMore = hasMoreSelected && !busy;
  const loadedSelected = visible.length > 0 && visible.every(todo => selected.has(selectionKey(todo)));

  function loadMore() {
    if (!canLoadMore) return;
    setSelectedLimit(Math.min(selectedLimit + PAGE_SIZE, matchingSelected.length));
  }

  useEffect(() => {
    if (!canLoadMore || !scrollBox.current || !sentinel.current || typeof IntersectionObserver !== "function") return;
    let triggered = false;
    const observer = new IntersectionObserver(entries => {
      if (!triggered && entries.some(entry => entry.isIntersecting)) {
        triggered = true;
        loadMore();
      }
    }, {root: scrollBox.current, rootMargin: "0px 0px 72px 0px"});
    observer.observe(sentinel.current);
    return () => { triggered = true; observer.disconnect(); };
  }, [canLoadMore, visible.length, selectedOnly, selectedSearch]);

  useLayoutEffect(() => {
    if (!scrollBox.current) return;
    scrollBox.current.scrollTop = selectedOnly ? 0 : allScrollTop.current;
    if (!selectedOnly) setFirstRow(Math.floor(scrollBox.current.scrollTop / TODO_ROW_HEIGHT));
  }, [selectedOnly]);

  function changeSearch(query: string) {
    if (selectedOnly) {
      setSelectedSearch(query);
      setSelectedLimit(PAGE_SIZE);
    } else {
      setAllSearch(query);
      setReload(previous => previous + 1);
      allScrollTop.current = 0;
      setFirstRow(0);
    }
    if (scrollBox.current) scrollBox.current.scrollTop = 0;
  }

  function openSelected() {
    allScrollTop.current = scrollBox.current?.scrollTop ?? 0;
    setSelectedSearch("");
    setSelectedLimit(PAGE_SIZE);
    setSelectedOnly(true);
  }

  function toggleLoadedSelection() {
    setSelected(previous => {
      const next = new Map(previous);
      for (const todo of visible) {
        if (loadedSelected) next.delete(selectionKey(todo));
        else next.set(selectionKey(todo), todo);
      }
      return next;
    });
  }

  function toggleTodo(todo: Todo, checked: boolean) {
    setSelected(previous => {
      const next = new Map(previous);
      if (checked) next.set(selectionKey(todo), todo);
      else next.delete(selectionKey(todo));
      return next;
    });
  }
  const settled = counts ? counts.total - counts.pending - counts.running : 0;
  const headline = !counts ? "Loading batch progress…" : counts.state === "cancelled" ? "Batch stopped"
    : counts.state === "paused" ? "Stopping · letting in-flight work finish"
    : counts.state === "completed_with_errors" ? "Finished with issues"
    : counts.state === "completed" ? "Batch complete" : "Deleting to-dos";
  return <main>
    <header><p className="eyebrow">ASHBATCH · INTERACTIVE DEMO</p><h1>Background deletes with AshBatch</h1>
    <p>Choose some to-dos and click Delete items. AshBatch runs the existing Ash delete action on the server, so the batch keeps going if you refresh or close the tab. Watch progress, stop items still waiting, and see the result for each to-do even after it’s gone.</p>
    <p>This demo also shows an optimal selection UX with persistent selections across pages and the ability to filter on only selected items.</p>
    <nav className="project-links" aria-label="About AshBatch">
      <a href="https://github.com/dev-guy/ash_batch" target="_blank" rel="noopener noreferrer">GitHub repository</a>
      <a href="https://ash-hq.org" target="_blank" rel="noopener noreferrer">Ash Framework</a>
      <a href="https://medium.com/@terrislinenbach/ashbatch-when-you-absolutely-positively-need-to-delete-500-resources-bd5caf858be4" target="_blank" rel="noopener noreferrer">Read the article on Medium</a>
    </nav></header>
    {error && <p role="alert" className="error">{error}</p>}
    <div className="panels">
      <section aria-labelledby="todo-heading" className={selectedOnly ? "selected-view" : undefined}>
      <div className="todo-heading-row">
        <h2 id="todo-heading">{selectedOnly ? "Selected to-dos only" : "To-do list"}</h2>
        {listId && <span className="selection-count" aria-live="polite">{selected.size} selected</span>}
      </div>
      {listId && <div className="todo-search">
        <label htmlFor="todo-search">{selectedOnly ? "Search selected items by name" : "Search to-dos by name"}</label>
        <div className="todo-search-row">
          <input id="todo-search" type="search" value={search} maxLength={100} placeholder="e.g. Call Fred"
            onChange={event=>changeSearch(event.target.value)}/>
          {search && <button type="button" className="secondary" onClick={()=>changeSearch("")}>Clear search</button>}
        </div>
      </div>}
      {listId && <div className="buttons">
        {selectedOnly ? <>
          <button type="button" className="secondary" disabled={locked || !selected.size}
            onClick={()=>setSelected(new Map())}>Clear all selections</button>
        </> : <>
          <button type="button" className="secondary" disabled={locked || !visible.length}
            onClick={toggleLoadedSelection}>{loadedSelected ? "Deselect loaded items" : "Select all loaded items"}</button>
          <button type="button" className="secondary" disabled={!selected.size}
            onClick={openSelected}>View selected items</button>
        </>}
        <button type="button" className="delete-items" disabled={locked || !selected.size} onClick={()=>void start()}>
          <svg viewBox="0 0 24 24" width="18" height="18" fill="none" stroke="currentColor"
            strokeWidth="2" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true" focusable="false">
            <path d="M3 6h18M8 6V4h8v2M5 6l1 14h12l1-14M10 10v6m4-6v6"/>
          </svg>
          {submitting ? "Submitting…" : selected.size ? "Delete items ("+selected.size+")" : "Delete items"}
        </button>
        <button type="button" className="secondary" disabled={locked} onClick={()=>void addTodos(5)}>{adding === 5 ? "Adding…" : "Add random to-dos"}</button>
        <button type="button" className="secondary" disabled={locked} onClick={()=>void addTodos(100)}>{adding === 100 ? "Adding…" : "Add 100 random to-dos"}</button>
        <button type="button" className="secondary" disabled={!active || !counts || counts.state === "paused" || stopPending || stopSent} onClick={()=>void stop()}>{stopPending ? "Stopping…" : "Stop"}</button>
      </div>}
      {selectedOnly && <div className="selected-notice">
        <span>Showing only selected items. Uncheck a to-do to remove it from this view.</span>
        <button type="button" className="banner-action" onClick={()=>setSelectedOnly(false)}>Back to all to-dos</button>
      </div>}
      {restoring ? <p role="status">Loading your to-do list…</p> : restoreFailed ?
        <button type="button" onClick={()=>void restoreSession()}>Retry connection</button> : !listId ? <p>Loading to-dos…</p> :
      !selectedOnly && !feed.loaded && feed.error ? <div>
        <p role="alert">{feed.error}</p>
        <button type="button" className="secondary" onClick={feed.retry}>Retry list</button>
      </div> : !selectedOnly && !feed.loaded ? <p role="status">Loading to-dos…</p> : !total ?
        <p>{search.trim() ? (selectedOnly ? "No selected to-dos match your search." : "No to-dos match your search.")
          : selectedOnly ? "No selected to-dos." : "No to-dos left in this sample."}</p> : <>
        <p className="list-count hint" aria-live="polite">
          {selectedOnly ? `Showing ${visible.length} of ${total} selected items` : `${total} to-dos · ${visible.length} loaded`}
        </p>
        <div className="todo-scroll" role="region" aria-label={selectedOnly ? "Selected items list" : "Scrollable to-do list"}
          tabIndex={0} ref={scrollBox} aria-busy={!selectedOnly && feed.loading}
          onScroll={event=>{if (!selectedOnly) setFirstRow(Math.floor(event.currentTarget.scrollTop / TODO_ROW_HEIGHT));}}>
          {!selectedOnly && <div aria-hidden="true" style={{height: feed.start * TODO_ROW_HEIGHT}}/>}
          <fieldset className={selectedOnly ? "todo-list" : "todo-list todo-window"} disabled={locked}>
            <legend className="sr-only">{selectedOnly ? "Selected to-dos" : "Select to-dos to delete"}</legend>
            {(selectedOnly ? visible.map((todo, index)=>({index, todo})) : feed.slots).map(({index, todo})=>todo
              ? <label className="todo" key={selectionKey(todo)}>
                  <input type="checkbox" checked={selected.has(selectionKey(todo))} onChange={e=>toggleTodo(todo, e.target.checked)}/>
                  <span>{todo.title}</span>
                </label>
              : <div className="todo-placeholder" key={"unloaded-" + index} aria-hidden="true"/>)}
          </fieldset>
          {!selectedOnly && <div aria-hidden="true" style={{height: (total - feed.end) * TODO_ROW_HEIGHT}}/>}
          {hasMoreSelected && <div className="scroll-more" ref={sentinel}>
            <button type="button" className="secondary" disabled={!canLoadMore} onClick={loadMore}>Load more</button>
          </div>}
        </div>
        {!selectedOnly && feed.loading && !feed.error && <p className="hint" role="status">Loading rows…</p>}
        {!selectedOnly && (feed.error ? <div>
          <p role="alert">{feed.error}</p>
          <button type="button" className="secondary" onClick={feed.retry}>Retry loading rows</button>
        </div> : feed.nextOffset < total && <div className="scroll-more">
          <button type="button" className="secondary" disabled={busy} onClick={()=>{
            if (scrollBox.current) scrollBox.current.scrollTop = feed.nextOffset * TODO_ROW_HEIGHT;
          }}>Load more</button>
        </div>)}
      </>}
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
