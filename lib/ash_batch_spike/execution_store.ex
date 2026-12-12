defmodule AshBatchSpike.ExecutionStore do
  @moduledoc false
  alias Ecto.Adapters.SQL

  def batch(repo, id) do
    case SQL.query!(
           repo,
           """
           SELECT id::text, tenant_id, owner_id, resource, action, action_input
           FROM ash_batches WHERE id = $1::text::uuid
           """,
           [id]
         ).rows do
      [[id, tenant, owner, resource, action, input]] ->
        {:ok,
         %{
           id: id,
           tenant_id: tenant,
           owner_id: owner,
           resource: resource,
           action: action,
           action_input: input
         }}

      [] ->
        {:error, :not_found}
    end
  end

  # Lock the item first in every fence/recovery operation. Committing this marker
  # is the boundary after which a dead worker's result is considered ambiguous.
  def authorize_execution(repo, item_id, token) do
    repo.transaction(fn ->
      case lock_lease(repo, item_id, token) do
        [false, nil, _] ->
          %{num_rows: 1} =
            SQL.query!(
              repo,
              """
              UPDATE ash_batch_item_attempts SET execution_started_at = clock_timestamp()
              WHERE item_id = $1::text::uuid AND lease_token = $2::text::uuid
              """,
              [item_id, token]
            )

          :ok

        _ ->
          repo.rollback(:stale_lease)
      end
    end)
  end

  def assert_started!(repo, item_id, token) do
    case lock_lease(repo, item_id, token) do
      [false, started, _] when not is_nil(started) -> :ok
      _ -> repo.rollback(:stale_lease)
    end
  end

  def recover(repo, batch_id, item_id, token) do
    %{rows: rows} =
      SQL.query!(repo, "SELECT state FROM ash_batches WHERE id = $1::text::uuid FOR UPDATE", [
        batch_id
      ])

    stopping? = rows == [["paused"]]

    case lock_lease(repo, item_id, token) do
      nil ->
        :settled

      [false, _, _] ->
        :not_due

      [true, nil, _] when stopping? ->
        transition(repo, item_id, token, "skipped", "abandoned", "stopped")

      [true, nil, attempts] when attempts < 3 ->
        transition(repo, item_id, token, "pending", "abandoned", "lease_expired")

      [true, nil, _] ->
        transition(repo, item_id, token, "failed", "abandoned", "start_attempts_exhausted")

      [true, _, _] ->
        transition(repo, item_id, token, "unknown", "unknown", "lease_expired")
    end
  end

  defp lock_lease(repo, item_id, token) do
    params = [item_id, token]

    case SQL.query!(
           repo,
           """
           SELECT id FROM ash_batch_items
           WHERE id = $1::text::uuid AND lease_token = $2::text::uuid AND state = 'leased'
           FOR UPDATE
           """,
           params
         ).rows do
      [] ->
        nil

      [_] ->
        # New statement after taking the lock: do not read an attempt snapshot
        # taken before a concurrent worker committed its execution marker.
        SQL.query!(
          repo,
          """
          SELECT i.lease_expires_at <= clock_timestamp(), a.execution_started_at, i.attempt_count
          FROM ash_batch_items i
          JOIN ash_batch_item_attempts a ON a.item_id = i.id AND a.lease_token = i.lease_token
          WHERE i.id = $1::text::uuid AND a.lease_token = $2::text::uuid
          """,
          params
        ).rows
        |> List.first()
    end
  end

  defp transition(repo, item_id, token, state, attempt, error) do
    %{num_rows: 1} =
      SQL.query!(
        repo,
        """
        UPDATE ash_batch_items
        SET state = $2::text, lease_token = NULL, lease_expires_at = NULL, last_error_code = $3,
            finished_at = CASE WHEN $2::text != 'pending' THEN clock_timestamp() END,
            updated_at = clock_timestamp()
        WHERE id = $1::text::uuid
        """,
        [item_id, state, if(state != "pending", do: error)]
      )

    %{num_rows: 1} =
      SQL.query!(
        repo,
        """
        UPDATE ash_batch_item_attempts
        SET state = $3, error_code = $4, finished_at = clock_timestamp()
        WHERE item_id = $1::text::uuid AND lease_token = $2::text::uuid
        """,
        [item_id, token, attempt, error]
      )

    if state == "pending", do: :requeued, else: :settled
  end

  def refresh_batch(repo, batch_id) do
    repo.transaction(fn ->
      SQL.query!(repo, "SELECT id FROM ash_batches WHERE id = $1::text::uuid FOR UPDATE", [
        batch_id
      ])

      SQL.query!(
        repo,
        """
        UPDATE ash_batches b SET
          state = CASE WHEN b.state = 'paused' THEN 'cancelled' WHEN EXISTS (
            SELECT 1 FROM ash_batch_items i WHERE i.batch_id = b.id
            AND i.state IN ('failed', 'unknown', 'blocked')
          ) THEN 'completed_with_errors' ELSE 'completed' END,
          finished_at = clock_timestamp(), updated_at = clock_timestamp()
        WHERE b.id = $1::text::uuid AND b.state IN ('running', 'paused')
        AND NOT EXISTS (
          SELECT 1 FROM ash_batch_items i WHERE i.batch_id = b.id
          AND i.state IN ('pending', 'leased')
        )
        """,
        [batch_id]
      )

      :ok
    end)
  end
end
