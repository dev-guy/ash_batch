defmodule AshBatch.Demo.Schema do
  use Ecto.Migration

  def up do
    Oban.Migration.up()
    unquote(Code.string_to_quoted!(AshPostgres.MigrationGenerator.AshFunctions.install(nil)))

    create table(:ash_batch_demo_todos, primary_key: false) do
      add(:list_id, :uuid, primary_key: true)
      add(:number, :integer, primary_key: true)
      add(:tenant_id, :text, null: false)
      add(:owner_id, :text, null: false)
      add(:title, :text, null: false)
      add(:slug, :text, null: false)
      add(:note, :text)
    end

    create(unique_index(:ash_batch_demo_todos, [:tenant_id, :list_id, :slug]))
  end

  def down do
    drop(table(:ash_batch_demo_todos))
    Oban.Migration.down()
    unquote(Code.string_to_quoted!(AshPostgres.MigrationGenerator.AshFunctions.drop(nil)))
  end
end

defmodule AshBatch.Demo.Rpc do
  use Plug.Router
  plug(Plug.Parsers, parsers: [:json], json_decoder: Jason, length: 100_000)
  plug(:match)
  plug(:dispatch)

  post "/rpc/run" do
    respond(conn, &AshTypescript.Rpc.run_action/3)
  end

  post "/rpc/validate" do
    respond(conn, &AshTypescript.Rpc.validate_action/3)
  end

  match(_, do: send_resp(conn, 404, "not found"))

  defp respond(conn, handler) do
    # Loopback integration fixture only. A real router must use real sessions,
    # CSRF controls, and the host's authorized tenant. Never deploy this plug.
    case Plug.Conn.get_req_header(conn, "authorization") do
      ["Bearer demo-" <> id] when id in ["alice", "bob"] ->
        tenant =
          if Plug.Conn.get_req_header(conn, "x-test-tenant") == ["other"],
            do: "other",
            else: "demo"

        conn =
          conn
          |> Ash.PlugHelpers.set_actor(%{id: id, tenants: ["demo", "other"]})
          |> Ash.PlugHelpers.set_tenant(tenant)

        # The real AshTypescript pipeline accepts a tenant parameter by default.
        # Here the client cannot override the tenant chosen by the host.
        result =
          handler.(
            :ash_batch_spike,
            conn,
            Map.delete(conn.body_params, "tenant")
          )

        conn |> put_resp_content_type("application/json") |> send_resp(200, Jason.encode!(result))

      _ ->
        send_resp(conn, 401, "authentication required")
    end
  end
end

defmodule AshBatch.Demo.Server do
  alias AshBatch.Demo.{Identity, Repo, Schema, Todo}
  alias Ecto.Adapters.SQL

  def boot do
    database = System.fetch_env!("ASHBATCH_TEST_DB")

    unless database =~ ~r/\Aashbatch_spike_test[0-9a-z_]*\z/,
      do: raise("Use a disposable test database")

    Application.put_env(:ash_batch_spike, Repo,
      hostname: "127.0.0.1",
      port: String.to_integer(System.get_env("PGPORT", "5432")),
      username: System.fetch_env!("PGUSER"),
      password: System.get_env("PGPASSWORD"),
      database: database,
      log: false
    )

    Application.put_env(:ash_batch_spike, :identity, Identity)
    Application.put_env(:ash_batch_spike, :target_domains, [AshBatch.Demo.Domain])
    Application.put_env(:ash_batch_spike, :oban, AshBatchDemoOban)
    {:ok, _} = Repo.start_link()
    Ecto.Migrator.run(Repo, "priv/repo/migrations", :up, all: true)
    Ecto.Migrator.up(Repo, 20_261_210_000_003, Schema)

    {:ok, _} =
      Oban.start_link(
        name: AshBatchDemoOban,
        repo: Repo,
        queues: [
          ash_batch: Application.get_env(:ash_batch_spike, :demo_workers, 4),
          ash_batch_recovery: 2
        ],
        lifeline: [interval: 500, rescue_after: 65_000],
        stage_interval: 100,
        log: false
      )
  end

  def seed(list, number, title, owner \\ "alice", tenant \\ "demo") do
    SQL.query!(
      Repo,
      """
      INSERT INTO ash_batch_demo_todos (list_id, number, title, slug, tenant_id, owner_id, note)
      VALUES ($1::text::uuid, $2, $3, $4, $5, $6, 'not in snapshot')
      """,
      [list, number, title, "todo-#{number}", tenant, owner]
    )

    %{list_id: list, number: number}
  end

  def verify_internal do
    list = Ecto.UUID.generate()
    one = seed(list, 10, "Loaded one")
    two = seed(list, 11, "Named identity")
    denied = seed(list, 12, "Bob only", "bob")
    opts = [actor: %{id: "alice", tenants: ["demo"]}, tenant: "demo"]
    {:error, :not_allowlisted} = AshBatch.create(Todo, :destroy, opts)

    {:error, :invalid_action_input} =
      AshBatch.create(Todo, :delete, opts ++ [input: %{unknown: true}])

    {:ok, draft} = AshBatch.create(Todo, :delete, opts)
    {:error, :record_unavailable} = AshBatch.add(draft, [one, denied], opts)
    {:ok, %{total: 0}} = AshBatch.get(draft, opts)
    {:error, :invalid_reference} = AshBatch.add(draft, [%{list_id: list}], opts)

    {:error, :invalid_reference} =
      AshBatch.add(draft, [%{list_id: list, number: 10, title: "forged"}], opts)

    {:error, :invalid_reference} = AshBatch.add(draft, [%URI{}], opts)
    {:ok, loaded} = Ash.get(Todo, one, opts)
    named = AshBatch.Reference.identity(:list_slug, %{list_id: list, slug: "todo-11"})
    {:ok, 2} = AshBatch.add(draft, [loaded, named], opts)
    {:ok, 0} = AshBatch.add(draft, [%{"list_id" => list, "number" => "11"}], opts)
    {:ok, 1} = AshBatch.remove(draft, [two], opts)
    {:ok, %{total: 1, pending: 1, running: 0}} = AshBatch.get(draft, opts)

    direct_write =
      Ash.ActionInput.for_action(
        AshBatch.BatchItem,
        :record_outcome,
        %{
          token: Ecto.UUID.generate(),
          item_id: Ecto.UUID.generate(),
          outcome: :succeeded
        },
        actor: opts[:actor]
      )

    {:error, _} = Ash.run_action(direct_write, authorize?: true)

    # Revocation after selection must be checked before executing the action.
    :persistent_term.put({Identity, "alice"}, false)

    try do
      {:ok, _} = AshBatch.submit(draft, opts)
      {:error, :not_draft} = AshBatch.add(draft, [loaded], opts)
      await(draft, opts, System.monotonic_time(:millisecond) + 15_000)
      {:ok, %{total: 1, failed: 1, succeeded: 0}} = AshBatch.get(draft, opts)

      {:ok, %{results: [%{last_error_code: "target_unavailable"}]}} =
        AshBatch.items(draft, opts ++ [state: "failed"])

      {:ok, %Todo{}} = Ash.get(Todo, one, opts)
    after
      :persistent_term.erase({Identity, "alice"})
    end

    IO.puts(
      "PASS: loaded structs, composite named identity, exact membership, tenant/authz and revocation"
    )
  end

  defp await(draft, opts, deadline) do
    case AshBatch.get(draft, opts) do
      {:ok, %{state: "completed_with_errors"}} ->
        :ok

      status ->
        if System.monotonic_time(:millisecond) >= deadline, do: raise(inspect(status))
        Process.sleep(50)
        await(draft, opts, deadline)
    end
  end
end
