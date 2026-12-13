// Uses the AshTypescript transport with the dedicated offset-paginated demo read.
import { executeActionRpcRequest } from "../todos/ash_rpc";

export type Todo = { listId: string; number: number; title: string };
export const PAGE_SIZE = 25;

type TodoPage = {
  results: Todo[];
  count: number;
  hasMore: boolean;
  offset: number;
  limit: number;
  type: "offset";
};

export async function listTodoPage(listId: string, offset: number, search: string, signal: AbortSignal) {
  const result = await executeActionRpcRequest<
    { success: true; data: TodoPage } | { success: false; errors: unknown }
  >({
    action: "list_demo_todo_page",
    input: { listId, search: search.trim() || undefined },
    fields: ["listId", "number", "title"],
    page: { offset, limit: PAGE_SIZE, count: true },
  }, { fetchOptions: { signal } });

  if (!result.success || result.data.type !== "offset" || !Number.isInteger(result.data.count)) {
    throw new Error("Could not load this page of to-dos.");
  }
  return result.data;
}
