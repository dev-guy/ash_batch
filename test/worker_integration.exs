# Run only against a disposable local database. See README for restart phases.
Mix.start()
Application.put_env(:ash, :default_string_length_count, :codepoints)

defmodule AshBatchSpike.TestRepo do
  use AshPostgres.Repo, otp_app: :ash_batch_spike
  def installed_extensions, do: ["ash-functions"]
  def min_pg_version, do: %Version{major: 16, minor: 0, patch: 0}
end

defmodule AshBatchSpike.TestResource do
  use Ash.Resource,
    otp_app: :ash_batch_spike,
    domain: AshBatchSpike.TestDomain,
    authorizers: [Ash.Policy.Authorizer],
    data_layer: AshPostgres.DataLayer

  postgres do
    table("ash_batch_fixture_records")
    repo(AshBatchSpike.TestRepo)
  end

  multitenancy do
    strategy(:attribute)
    attribute(:tenant_id)
  end

  attributes do
    uuid_primary_key(:id)
    attribute(:tenant_id, :string, allow_nil?: false)
    attribute(:owner_id, :string, allow_nil?: false)
    attribute(:touches, :integer, default: 0, allow_nil?: false)
  end

  actions do
    defaults([:read, :destroy])

    update :touch do
      change(atomic_update(:touches, expr(touches + 1)))
    end

    update :required_arg do
      argument(:label, :string, allow_nil?: false)
      change(atomic_update(:touches, expr(touches + 1)))
    end

    update :error_after_write do
      require_atomic?(false)
      change(atomic_update(:touches, expr(touches + 1)))

      change(fn changeset, _ ->
        Ash.Changeset.after_action(changeset, fn _, _ -> {:error, "rollback fixture"} end)
      end)
    end

    update :touch_then_block do
      require_atomic?(false)
      change(atomic_update(:touches, expr(touches + 1)))

      change(fn changeset, _ ->
        Ash.Changeset.after_transaction(changeset, fn _, result ->
          if System.get_env("ASHBATCH_PHASE") == "seed_crash" and match?({:ok, _}, result) do
            parent = :persistent_term.get({AshBatchSpike, :test_parent})
            send(parent, :mutation_committed)
            Process.sleep(:infinity)
          end

          result
        end)
      end)
    end
  end

  policies do
    policy always() do
      authorize_if(expr(owner_id == ^actor(:id)))
    end
  end
end

defmodule AshBatchSpike.TestDomain do
  use Ash.Domain, otp_app: :ash_batch_spike, validate_config_inclusion?: false

  resources do
    resource(AshBatchSpike.TestResource)
  end
end

defmodule AshBatchSpike.TestResolver do
  @behaviour AshBatchSpike.Action

  @impl true
  def resolve(%{resource: "fixture", action: action, owner_id: owner, tenant_id: tenant}, _key)
      when owner in ["user", "other"] and tenant in ["test", "other_tenant"] do
    case action do
      "touch" ->
        target(owner, tenant, :touch, :transactional)

      "invalid" ->
        target(owner, tenant, :required_arg, :transactional)

      "rollback" ->
        target(owner, tenant, :error_after_write, :transactional)

      "destroy" ->
        target(owner, tenant, :destroy, :transactional)

      "after_commit" ->
        target(owner, tenant, :touch_then_block, :conservative)

      "before_start" ->
        if System.get_env("ASHBATCH_PHASE") == "seed_crash" do
          send(:persistent_term.get({AshBatchSpike, :test_parent}), :claimed_but_not_started)
          Process.sleep(:infinity)
        end

        target(owner, tenant, :touch, :transactional)

      _ ->
        {:error, :not_allowlisted}
    end
  end

  def resolve(_, _), do: {:error, :not_allowlisted}

  defp target(owner, tenant, action, mode) do
    {:ok,
     %{
       actor: %{id: owner},
       tenant: tenant,
       resource: AshBatchSpike.TestResource,
       domain: AshBatchSpike.TestDomain,
       action: action,
       mode: mode
     }}
  end
end

defmodule AshBatchSpike.TestSchema do
  use Ecto.Migration

  def up do
    Oban.Migration.up()
    unquote(Code.string_to_quoted!(AshPostgres.MigrationGenerator.AshFunctions.install(nil)))

    create table(:ash_batch_fixture_records, primary_key: false) do
      add(:id, :uuid, primary_key: true)
      add(:tenant_id, :string, null: false)
      add(:owner_id, :string, null: false)
      add(:touches, :integer, default: 0, null: false)
    end
  end

  def down do
    drop(table(:ash_batch_fixture_records))
    Oban.Migration.down()
    unquote(Code.string_to_quoted!(AshPostgres.MigrationGenerator.AshFunctions.drop(nil)))
  end
end

defmodule AshBatchSpike.Verify do
  alias AshBatchSpike.{ExecutionStore, Runner, Store, TestRepo, TestSchema}
  alias Ecto.Adapters.SQL

  def boot do
    database = System.fetch_env!("ASHBATCH_TEST_DB")

    unless String.starts_with?(database, "ashbatch_spike_test"),
      do: raise("Use a disposable test database")

    Application.put_env(:ash_batch_spike, TestRepo,
      hostname: "127.0.0.1",
      port: String.to_integer(System.get_env("PGPORT", "5432")),
      username: System.fetch_env!("PGUSER"),
      password: System.get_env("PGPASSWORD"),
      database: database,
      log: false
    )

    Application.put_env(:ash_batch_spike, :repo, TestRepo)
    Application.put_env(:ash_batch_spike, :ash_domains, [AshBatchSpike.TestDomain])
    Application.put_env(:ash_batch_spike, :resolver, AshBatchSpike.TestResolver)
    Application.put_env(:ash_batch_spike, :lease_seconds, 4)

    for app <- [:ash_postgres, :oban], do: {:ok, _} = Application.ensure_all_started(app)
    {:ok, _} = TestRepo.start_link()

    Ecto.Migrator.run(TestRepo, Path.expand("../priv/repo/migrations", __DIR__), :up, all: true)
    Ecto.Migrator.up(TestRepo, 20_261_210_000_004, TestSchema)
  end

  def start_oban do
    {:ok, _} = AshBatchSpike.Application.start(:normal, [])

    {:ok, _} =
      Oban.start_link(
        name: SmokeOban,
        repo: TestRepo,
        queues: [ash_batch: 4, ash_batch_recovery: 2],
        lifeline: [interval: 500, rescue_after: 65_000],
        stage_interval: 100,
        log: false
      )
  end

  def suite do
    id = record()
    batch = draft("touch", [id])

    {:error, {:submitted, :not_found}} = Runner.submit(SmokeOban, batch, "test", "other")

    # Force the job insert to fail and verify the draft is not stranded as running.
    sql("ALTER TABLE oban_jobs ADD CONSTRAINT reject_test_insert CHECK (false) NOT VALID")

    try do
      case Runner.submit(SmokeOban, batch, "test", "user") do
        {:error, _} -> :ok
        _ -> raise "job should not have inserted"
      end
    rescue
      _ in [Postgrex.Error, Ecto.ConstraintError] -> :ok
    after
      sql("ALTER TABLE oban_jobs DROP CONSTRAINT reject_test_insert")
    end

    [["draft"]] = sql("SELECT state FROM ash_batches WHERE id = $1::text::uuid", [batch]).rows
    [[0]] = sql("SELECT count(*) FROM oban_jobs WHERE args->>'batch_id' = $1", [batch]).rows

    {:ok, _} = Runner.submit(SmokeOban, batch, "test", "user")
    await_batch(batch, "completed")
    [["succeeded", 1]] = states(batch)
    1 = touches(id)

    for {action, record_id} <- [
          {"invalid", id},
          {"rollback", id},
          {"touch", record("other")},
          {"touch", record("user", "other_tenant")}
        ] do
      b = submit(action, [record_id])
      await_batch(b, "completed_with_errors")
      [["failed", 1]] = states(b)
    end

    1 = touches(id)

    b = submit("destroy", [id])
    await_batch(b, "completed")
    [["succeeded", 1]] = states(b)
    [] = sql("SELECT touches FROM ash_batch_fixture_records WHERE id = $1::text::uuid", [id]).rows

    b = submit("touch", [])
    await_batch(b, "completed")
    [] = states(b)
    # Two workers cannot both cross the execution boundary on one claim.
    fenced = draft("touch", [record()])
    :ok = Store.submit(TestRepo, fenced)
    {:ok, [item]} = Store.claim(TestRepo, fenced, 1)

    outcomes =
      for _ <- 1..2 do
        Task.async(fn -> ExecutionStore.authorize_execution(TestRepo, item.id, item.token) end)
      end
      |> Task.await_many()
      |> Enum.sort()

    [{:error, :stale_lease}, {:ok, :ok}] = outcomes

    IO.puts(
      "PASS: transactional submit rollback, actual Oban queue and Ash update/destroy, actor/tenant denial, failed-action rollback, empty batch, concurrent token fence"
    )
  end

  def seed_crash do
    :persistent_term.put({AshBatchSpike, :test_parent}, self())
    id = record()
    id2 = record()
    first = submit("after_commit", [id])
    second = submit("before_start", [id2])

    for _ <- 1..2 do
      receive do
        marker when marker in [:mutation_committed, :claimed_but_not_started] -> :ok
      after
        12_000 -> raise "workers did not reach both crash points"
      end
    end

    [["leased", 1]] = states(first)
    [["leased", 1]] = states(second)
    1 = touches(id)
    0 = touches(id2)
    IO.puts("PASS: reached both crash points; halting worker VM without shutdown")
    System.halt(32)
  end

  def check_restart do
    for {action, result, final, earlier} <- [
          {"after_commit", "unknown", "completed_with_errors", [["unknown"]]},
          {"before_start", "succeeded", "completed", [["abandoned"], ["succeeded"]]}
        ] do
      [[batch, item, record]] =
        sql(
          """
          SELECT b.id::text, i.id::text, i.resource_key->>'id'
          FROM ash_batches b JOIN ash_batch_items i ON i.batch_id = b.id WHERE b.action = $1
          """,
          [action]
        ).rows

      await_batch(batch, final)
      [[^result, 1]] = states(batch)
      1 = touches(record)

      ^earlier =
        sql(
          "SELECT state FROM ash_batch_item_attempts WHERE item_id = $1::text::uuid ORDER BY attempt_number",
          [item]
        ).rows

      [[old_token]] =
        sql(
          """
          SELECT lease_token::text FROM ash_batch_item_attempts
          WHERE item_id = $1::text::uuid AND attempt_number = 1
          """,
          [item]
        ).rows

      {:error, :stale_lease} = ExecutionStore.authorize_execution(TestRepo, item, old_token)
      {:error, :stale_lease} = Store.finish(TestRepo, item, old_token, :succeeded)
    end

    IO.puts(
      "PASS: after worker and PostgreSQL restart, committed action wasn't replayed, pre-start claim safely retried, stale tokens were rejected"
    )
  end

  defp record(owner \\ "user", tenant \\ "test") do
    id = Ecto.UUID.generate()

    sql(
      "INSERT INTO ash_batch_fixture_records (id, owner_id, tenant_id) VALUES ($1::text::uuid, $2, $3)",
      [id, owner, tenant]
    )

    id
  end

  defp draft(action, ids) do
    {:ok, batch} =
      Store.create(TestRepo, %{
        tenant_id: "test",
        owner_id: "user",
        resource: "fixture",
        action: action
      })

    {:ok, _} = Store.add_ids(TestRepo, batch, Enum.map(ids, &%{id: &1}))
    batch
  end

  defp submit(action, ids) do
    id = draft(action, ids)
    {:ok, _} = Runner.submit(SmokeOban, id, "test", "user")
    id
  end

  defp states(batch), do: Enum.sort(Store.status(TestRepo, batch).rows)

  defp touches(id) do
    [[n]] =
      sql("SELECT touches FROM ash_batch_fixture_records WHERE id = $1::text::uuid", [id]).rows

    n
  end

  defp await_batch(id, expected),
    do: await_batch(id, expected, System.monotonic_time(:millisecond) + 18_000)

  defp await_batch(id, expected, stop) do
    case sql("SELECT state FROM ash_batches WHERE id = $1::text::uuid", [id]).rows do
      [[^expected]] ->
        :ok

      actual ->
        if System.monotonic_time(:millisecond) >= stop,
          do:
            raise(
              "batch expected #{expected}, got #{inspect(actual)} with #{inspect(states(id))}"
            )

        Process.sleep(75)
        await_batch(id, expected, stop)
    end
  end

  defp sql(query, params \\ []), do: SQL.query!(TestRepo, query, params)
end

AshBatchSpike.Verify.boot()
AshBatchSpike.Verify.start_oban()

case System.get_env("ASHBATCH_PHASE", "suite") do
  "suite" -> AshBatchSpike.Verify.suite()
  "seed_crash" -> AshBatchSpike.Verify.seed_crash()
  "verify_restart" -> AshBatchSpike.Verify.check_restart()
end
