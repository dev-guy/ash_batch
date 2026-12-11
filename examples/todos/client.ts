import {
  addToDeleteBatch,
  createDeleteBatch,
  deleteBatchItems,
  deleteBatchProgress,
  listTodos,
  removeFromDeleteBatch,
  submitDeleteBatch,
} from "./ash_rpc.ts";

type Transport = {
  headers?: Record<string, string>;
  customFetch?: typeof fetch;
};

type TodoReference = Parameters<typeof addToDeleteBatch>[0]["input"]["references"][number];
type IdentifiedBatch = { id: Parameters<typeof addToDeleteBatch>[0]["input"]["batchId"] };

const keys = (todos: readonly TodoReference[]): TodoReference[] =>
  todos.map(({ listId, number }) => ({ listId, number }));

export const todoBatches = (transport: Transport = {}) => ({
  list: () => listTodos({ ...transport, fields: ["listId", "number", "title"] }),
  create: () => createDeleteBatch({ ...transport, fields: ["id", "state"] }),
  add: (batch: IdentifiedBatch, selected: readonly TodoReference[]) =>
    addToDeleteBatch({ ...transport, input: { batchId: batch.id, references: keys(selected) } }),
  remove: (batch: IdentifiedBatch, selected: readonly TodoReference[]) =>
    removeFromDeleteBatch({ ...transport, input: { batchId: batch.id, references: keys(selected) } }),
  submit: (batch: IdentifiedBatch) =>
    submitDeleteBatch({ ...transport, input: { batchId: batch.id }, fields: ["id", "state"] }),
  progress: (batch: IdentifiedBatch) =>
    deleteBatchProgress({
      ...transport,
      input: { batchId: batch.id },
      fields: ["state", "total", "pending", "running", "succeeded", "failed", "unknown"],
    }),
  items: (batch: IdentifiedBatch, state?: string, after?: string, limit = 25) =>
    deleteBatchItems({
      ...transport,
      input: { batchId: batch.id, state, after, limit },
      fields: ["after", { items: ["id", "state", "snapshot", "resourceKey", "lastErrorCode"] }],
    }),
});
