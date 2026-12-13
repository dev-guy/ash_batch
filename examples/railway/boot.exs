alias AshBatch.Demo.{Domain, Identity, ReactPublic, Repo, Schema}

if Node.alive?() or Mix.env() != :test do
  raise "Use the dedicated hosted demo node in MIX_ENV=test"
end

uri = URI.parse(System.fetch_env!("ASHBATCH_DATABASE_URL"))
local? = System.get_env("ASHBATCH_DEMO_LOCAL") == "1"
project = System.get_env("ASHBATCH_RAILWAY_PROJECT_ID")
railway_project = System.get_env("RAILWAY_PROJECT_ID")

allowed_database? =
  if local? do
    is_nil(railway_project) and uri.host == "postgres" and uri.path == "/ashbatch_demo" and
      is_binary(uri.userinfo) and String.starts_with?(uri.userinfo, "ashbatch_demo:")
  else
    is_binary(project) and project != "" and railway_project == project and
      is_binary(uri.host) and String.ends_with?(uri.host, ".railway.internal") and
      uri.path in ["/railway", "/ashbatch_demo"]
  end

unless uri.scheme in ["postgres", "postgresql"] and allowed_database? and
         is_binary(uri.userinfo) and is_nil(uri.query) and is_nil(uri.fragment) do
  raise "Configure a dedicated, private demo database. See examples/railway/README.md."
end

origin = URI.parse(System.fetch_env!("ASHBATCH_DEMO_ORIGIN"))

origin_ok? =
  if local?,
    do: origin.scheme == "http" and origin.host == "localhost",
    else: origin.scheme == "https" and is_binary(origin.host)

unless origin_ok? and origin.path in [nil, ""] and is_nil(origin.userinfo) and
         is_nil(origin.query) and is_nil(origin.fragment) do
  raise "Set ASHBATCH_DEMO_ORIGIN to the demo origin without a path or trailing slash."
end

Application.put_env(:ash_batch_spike, :public_demo_origin, URI.to_string(origin))

socket_options =
  case :inet.getaddr(String.to_charlist(uri.host), :inet) do
    {:ok, _} -> []
    _ -> [:inet6]
  end

delete_concurrency =
  case System.get_env("ASHBATCH_DEMO_DELETE_CONCURRENCY") do
    nil ->
      ReactPublic.delete_concurrency()

    raw ->
      case Integer.parse(raw) do
        {n, ""} when n in 1..10 -> n
        _ -> raise "ASHBATCH_DEMO_DELETE_CONCURRENCY must be an integer from 1 through 10"
      end
  end

Application.put_env(:ash_batch_spike, :public_demo_delete_concurrency, delete_concurrency)

Application.put_env(:ash_batch_spike, Repo,
  url: URI.to_string(uri),
  socket_options: socket_options,
  pool_size: max(5, delete_concurrency + 3),
  log: false
)

Application.put_env(:ash_batch_spike, :identity, Identity)
Application.put_env(:ash_batch_spike, :target_domains, [Domain])
Application.put_env(:ash_batch_spike, :oban, AshBatchDemoOban)

port = System.fetch_env!("PORT") |> String.to_integer()

children = [
  Repo,
  Supervisor.child_spec(
    {Task,
     fn ->
       Ecto.Migrator.run(Repo, "priv/repo/migrations", :up, all: true)
       Ecto.Migrator.up(Repo, 20_261_210_000_003, Schema)

       {:ok, _} =
         Oban.start_link(
           name: AshBatchDemoOban,
           repo: Repo,
           queues: [ash_batch: delete_concurrency, ash_batch_recovery: 1],
           pruner: [interval: {10, :minutes}, max_age: {10, :minutes}],
           lifeline: [interval: 1_000, rescue_after: 65_000],
           stage_interval: 500,
           log: false
         )

       Application.put_env(:ash_batch_spike, :livebook_demo_ready, true)
       notebook = File.read!("examples/railway/ashbatch.livemd")
       cells = Regex.scan(~r/```elixir\n(.*?)\n```/s, notebook, capture: :all_but_first)
       4 = length(cells)
       source = Enum.map_join(cells, "\n\n", fn [cell] -> cell end)

       {%{deleted: ["Call Fred", "File the report"], untouched: "Keep this one"}, _} =
         Code.eval_string(source, [], file: "examples/railway/ashbatch.livemd")

       IO.puts(
         "AshBatch demo smoke test passed: two deleted, one untouched, saved results verified"
       )

       Application.put_env(:ash_batch_spike, :interactive_demo_delay_ms, {"react_demo", 1300})
       AshBatch.Demo.PublicDemo.prepare!()

       {:ok, _public_demo} =
         Bandit.start_link(plug: AshBatch.Demo.PublicDemo, ip: {0, 0, 0, 0}, port: port)

       IO.puts("Public AshBatch demo ready; no Livebook editor is running")
       Process.sleep(:infinity)
     end},
    id: :ashbatch_livebook_demo_owner,
    restart: :temporary
  )
]

child = %{
  id: :ashbatch_railway_demo,
  start: {Supervisor, :start_link, [children, [strategy: :one_for_all]]}
}

{:ok, _pid} = Supervisor.start_child(AshBatchSpike.Supervisor, child)
