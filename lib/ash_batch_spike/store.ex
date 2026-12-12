defmodule AshBatchSpike.Store do
  @moduledoc """
  Experimental PostgreSQL-backed batch membership and claiming layer.

  This is a spike, NOT a public Ash extension API. It requires a configured
  Ecto Repo and the migration in priv/repo/migrations.
  """

  alias Ecto.Adapters.SQL

  @doc "Create a draft batch. Resource/action must be validated against an allowlist by the caller."
  def create(
        repo,
        %{tenant_id: tenant, owner_id: owner, resource: resource, action: action} = attrs
      ) do
    id = Ecto.UUID.generate()
    now = DateTime.utc_now()

    SQL.query!(
      repo,
      """
      INSERT INTO ash_batches (id, tenant_id, owner_id, resource, action, action_input, state, inserted_at, updated_at)
      VALUES ($1::text::uuid, $2, $3, $4, $5, $6::text::jsonb, 'draft', $7, $7)
      """,
      [id, tenant, owner, resource, action, Jason.encode!(Map.get(attrs, :input, %{})), now]
    )

    {:ok, id}
  end

  @doc "Add a page of pre-authorized primary keys. Repeated keys are deduplicated."
  def add_ids(repo, batch_id, keys) when is_list(keys) do
    repo.transaction(fn ->
      %{rows: [[state]]} =
        SQL.query!(repo, "SELECT state FROM ash_batches WHERE id = $1::text::uuid FOR UPDATE", [
          batch_id
        ])

      if state != "draft", do: repo.rollback(:not_draft)

      Enum.each(keys, fn key ->
        canonical = canonical_key(key)
        hash = :crypto.hash(:sha256, canonical)

        SQL.query!(
          repo,
          """
          INSERT INTO ash_batch_items
            (id, batch_id, resource_key, resource_key_hash, state, inserted_at, updated_at)
          VALUES ($1::text::uuid, $2::text::uuid, $3::text::jsonb, $4, 'pending', now(), now())
          ON CONFLICT (batch_id, resource_key_hash) DO NOTHING
          """,
          [Ecto.UUID.generate(), batch_id, canonical, hash]
        )
      end)

      length(keys)
    end)
  end

  @doc false
  def edit(repo, batch_id, scope, mode, entries) when mode in [:add, :remove] do
    repo.transaction(fn ->
      rows =
        SQL.query!(
          repo,
          """
          SELECT state FROM ash_batches
          WHERE id = $1::text::uuid AND tenant_id = $2 AND owner_id = $3 FOR UPDATE
          """,
          [batch_id, scope.tenant_id, scope.id]
        ).rows

      case rows do
        [["draft"]] -> :ok
        [] -> repo.rollback(:not_found)
        _ -> repo.rollback(:not_draft)
      end

      Enum.reduce(entries, 0, fn %{key: key} = entry, count ->
        canonical = canonical_key(key)
        hash = :crypto.hash(:sha256, canonical)

        result =
          case mode do
            :add ->
              snapshot = if entry.snapshot, do: Jason.encode!(entry.snapshot)

              SQL.query!(
                repo,
                """
                INSERT INTO ash_batch_items
                  (id, batch_id, resource_key, resource_key_hash, snapshot, state, inserted_at, updated_at)
                VALUES ($1::text::uuid, $2::text::uuid, $3::text::jsonb, $4, $5::text::jsonb,
                        'pending', clock_timestamp(), clock_timestamp())
                ON CONFLICT (batch_id, resource_key_hash) DO NOTHING
                """,
                [Ecto.UUID.generate(), batch_id, canonical, hash, snapshot]
              )

            :remove ->
              SQL.query!(
                repo,
                """
                DELETE FROM ash_batch_items WHERE batch_id = $1::text::uuid
                  AND resource_key_hash = $2 AND resource_key = $3::text::jsonb
                """,
                [batch_id, hash, canonical]
              )
          end

        count + result.num_rows
      end)
    end)
  end

  @doc "Remove a page of keys while batch is still draft."
  def remove_ids(repo, batch_id, keys) when is_list(keys) do
    repo.transaction(fn ->
      %{rows: [[state]]} =
        SQL.query!(repo, "SELECT state FROM ash_batches WHERE id = $1::text::uuid FOR UPDATE", [
          batch_id
        ])

      if state != "draft", do: repo.rollback(:not_draft)

      Enum.each(keys, fn key ->
        SQL.query!(
          repo,
          """
          DELETE FROM ash_batch_items WHERE batch_id = $1::text::uuid AND resource_key_hash = $2
          """,
          [batch_id, :crypto.hash(:sha256, canonical_key(key))]
        )
      end)
    end)
  end

  @doc "Freeze membership and start processing."
  def submit(repo, batch_id) do
    %{num_rows: n} =
      SQL.query!(
        repo,
        """
        UPDATE ash_batches SET state = 'running', submitted_at = now(), updated_at = now()
        WHERE id = $1::text::uuid AND state = 'draft'
        """,
        [batch_id]
      )

    if n == 1, do: :ok, else: {:error, :not_draft}
  end

  @doc "Stop admitting pending items and let claims already in flight settle."
  def stop(repo, batch_id, tenant_id, owner_id) do
    repo.transaction(fn ->
      case SQL.query!(
             repo,
             """
             SELECT state FROM ash_batches
             WHERE id = $1::text::uuid AND tenant_id = $2 AND owner_id = $3
             FOR UPDATE
             """,
             [batch_id, tenant_id, owner_id]
           ).rows do
        [["running"]] ->
          SQL.query!(
            repo,
            """
            UPDATE ash_batches SET state = 'paused', updated_at = clock_timestamp()
            WHERE id = $1::text::uuid
            """,
            [batch_id]
          )

          SQL.query!(
            repo,
            """
            UPDATE ash_batch_items SET state = 'skipped', last_error_code = 'stopped',
              finished_at = clock_timestamp(), updated_at = clock_timestamp()
            WHERE batch_id = $1::text::uuid AND state = 'pending'
            """,
            [batch_id]
          )

          :ok

        [[state]] when state in ["paused", "cancelled", "completed", "completed_with_errors"] ->
          :ok

        [["draft"]] ->
          repo.rollback(:not_submitted)

        [] ->
          repo.rollback(:not_found)
      end
    end)
  end

  @doc "Claim up to `limit` items; competing workers skip locked rows."
  def claim(repo, batch_id, limit, lease_seconds \\ 120)
      when is_integer(limit) and limit > 0 and limit <= 1000 and
             is_integer(lease_seconds) and lease_seconds > 0 do
    repo.transaction(fn ->
      # Serialize claim admission and Stop using the same parent lock.
      SQL.query!(repo, "SELECT id FROM ash_batches WHERE id = $1::text::uuid FOR UPDATE", [
        batch_id
      ])

      # Only pending items are automatically claimed. Expired leases are NOT
      # automatically retried: their side effects may have committed.
      %{rows: rows} =
        SQL.query!(
          repo,
          """
          SELECT i.id::text, i.resource_key::text, i.attempt_count
          FROM ash_batch_items i JOIN ash_batches b ON b.id = i.batch_id
          WHERE i.batch_id = $1::text::uuid AND b.state = 'running' AND i.state = 'pending'
          ORDER BY i.inserted_at, i.id
          FOR UPDATE OF i SKIP LOCKED
          LIMIT $2
          """,
          [batch_id, limit]
        )

      Enum.map(rows, fn [id, key_json, attempts] ->
        token = Ecto.UUID.generate()

        SQL.query!(
          repo,
          """
          UPDATE ash_batch_items SET state = 'leased', lease_token = $2::text::uuid,
            lease_expires_at = now() + ($3 * interval '1 second'),
            attempt_count = attempt_count + 1, started_at = now(), updated_at = now()
          WHERE id = $1::text::uuid
          """,
          [id, token, lease_seconds]
        )

        SQL.query!(
          repo,
          """
          INSERT INTO ash_batch_item_attempts
            (id, item_id, attempt_number, lease_token, started_at)
          VALUES ($1::text::uuid, $2::text::uuid, $3, $4::text::uuid, now())
          """,
          [Ecto.UUID.generate(), id, attempts + 1, token]
        )

        %{id: id, key: Jason.decode!(key_json), token: token}
      end)
    end)
  end

  @doc "Complete a claimed item only if its lease token still matches."
  def finish(repo, item_id, token, outcome, error_code \\ nil)
      when outcome in [:succeeded, :failed, :skipped, :unknown] do
    repo.transaction(fn ->
      %{num_rows: n} =
        SQL.query!(
          repo,
          """
          UPDATE ash_batch_items SET state = $3, finished_at = now(),
            lease_token = NULL, lease_expires_at = NULL, last_error_code = $4,
            updated_at = now()
          WHERE id = $1::text::uuid AND lease_token = $2::text::uuid AND state = 'leased'
          """,
          [item_id, token, Atom.to_string(outcome), error_code]
        )

      if n != 1, do: repo.rollback(:stale_lease)

      %{num_rows: 1} =
        SQL.query!(
          repo,
          """
          UPDATE ash_batch_item_attempts SET state = $3, error_code = $4, finished_at = now()
          WHERE item_id = $1::text::uuid AND lease_token = $2::text::uuid
          """,
          [item_id, token, Atom.to_string(outcome), error_code]
        )

      :ok
    end)
  end

  @doc "Mark expired leases unknown, requiring reconciliation before retry."
  def mark_expired_unknown(repo) do
    SQL.query!(
      repo,
      """
      WITH expired AS (
        UPDATE ash_batch_items
        SET state = 'unknown', lease_expires_at = NULL, updated_at = now()
        WHERE state = 'leased' AND lease_expires_at < now()
        RETURNING id, lease_token
      ), marked_attempts AS (
        UPDATE ash_batch_item_attempts AS a
        SET state = 'unknown', error_code = 'lease_expired', finished_at = now()
        FROM expired
        WHERE a.item_id = expired.id AND a.lease_token = expired.lease_token
      )
      SELECT id FROM expired
      """,
      []
    )
  end

  @doc "Return counts by state, including zero-item batches."
  def status(repo, batch_id) do
    SQL.query!(
      repo,
      """
      SELECT state, count(*)::bigint FROM ash_batch_items
      WHERE batch_id = $1::text::uuid GROUP BY state
      """,
      [batch_id]
    )
  end

  defp canonical_key(key) when is_map(key) do
    key
    |> Enum.map(fn {k, v} -> {to_string(k), v} end)
    |> Enum.sort_by(&elem(&1, 0))
    |> Map.new()
    |> Jason.encode!()
  end
end
