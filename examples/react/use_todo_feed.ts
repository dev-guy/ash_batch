import { useEffect, useRef, useState } from "react";
import { listTodoPage, PAGE_SIZE, type Todo } from "./todo_page";

export const TODO_ROW_HEIGHT = 44;
type Cache = { key: string; pages: Map<number, Todo[]>; count?: number };

export function useTodoFeed(listId: string | undefined, search: string, revision: number, firstRow: number) {
  const key = JSON.stringify([listId, search, revision]);
  const cache = useRef<Cache>({key: "", pages: new Map()});
  const [snapshot, setSnapshot] = useState(cache.current);
  const [error, setError] = useState<{request: string; message: string}>();
  const [attempt, setAttempt] = useState(0);
  const current = snapshot.key === key ? snapshot : undefined;
  const count = current?.count ?? 0;
  const activeRow = Math.min(firstRow, Math.max(0, count - 1));
  const pageIndex = Math.floor(activeRow / PAGE_SIZE);
  const firstPage = Math.max(0, pageIndex - 1);
  const lastPage = pageIndex + 1;
  // The panel is at most 384px tall; 12 rows include the viewport plus lookahead.
  const needNext = activeRow + 12 >= (pageIndex + 1) * PAGE_SIZE &&
    (pageIndex + 1) * PAGE_SIZE < count;
  const request = JSON.stringify([key, pageIndex, needNext, attempt]);

  useEffect(() => {
    if (!listId) return;
    const controller = new AbortController();
    const previous = cache.current.key === key ? cache.current : {key, pages: new Map<number, Todo[]>()};
    // Keep at most the current page and one neighbor on either side.
    const pages = new Map([...previous.pages].filter(([index]) => index >= firstPage && index <= lastPage));
    cache.current = {...previous, pages};
    setSnapshot(cache.current);

    const needed = (needNext ? [pageIndex, pageIndex + 1] : [pageIndex]).filter(index => !pages.has(index));
    if (!needed.length) return;
    const timer = setTimeout(() => {
      for (const index of needed) {
        void listTodoPage(listId, index * PAGE_SIZE, search, controller.signal).then(page => {
          if (controller.signal.aborted) return;
          const next = new Map(cache.current.pages);
          next.set(index, page.results);
          cache.current = {key, pages: next, count: page.count};
          setSnapshot(cache.current);
        }).catch(() => {
          if (!controller.signal.aborted) setError({request, message: "Couldn’t load these to-dos."});
        });
      }
    }, previous.count === undefined ? 140 : 0);
    return () => { clearTimeout(timer); controller.abort(); };
  }, [key, request, listId, search, firstPage, lastPage, pageIndex, needNext]);

  const start = firstPage * PAGE_SIZE;
  const end = Math.min(count, (lastPage + 1) * PAGE_SIZE);
  const slots = Array.from({length: Math.max(0, end - start)}, (_, i) => {
    const index = start + i;
    return {index, todo: current?.pages.get(Math.floor(index / PAGE_SIZE))?.[index % PAGE_SIZE]};
  });
  const unique = new Map(slots.flatMap(({todo}) => todo ? [[todo.number, todo] as const] : []));
  return {
    rows: [...unique.values()],
    slots,
    start,
    end,
    total: count,
    loaded: current?.count !== undefined,
    loading: !current?.pages.has(pageIndex),
    error: error?.request === request ? error.message : undefined,
    nextOffset: (pageIndex + 1) * PAGE_SIZE,
    retry: () => { setError(undefined); setAttempt(previous => previous + 1); },
  };
}
