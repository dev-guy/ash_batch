# Local demo only. This deliberately refuses other DB names and local ports.
if node() != :"ashbatch_demo@127.0.0.1" or Mix.env() != :test do
  raise "Run the local Livebook demo launcher from examples/livebook/README.md."
end

System.put_env(%{
  "ASHBATCH_TEST_DB" => "ashbatch_spike_test_livebook",
  "PGPORT" => "55432",
  "PGUSER" => "ashbatch_demo",
  "PGPASSWORD" => "ashbatch_demo"
})

# Keep the linked Repo and Oban supervisors alive after Mix finishes the
# startup script. Livebook evaluates from a separate process.
child =
  Supervisor.child_spec(
    {Task,
     fn ->
       AshBatch.Demo.Server.boot()
       Application.put_env(:ash_batch_spike, :livebook_demo_ready, true)
       IO.puts("AshBatch demo ready at #{Node.self()}. No HTTP fixture server was started.")
       Process.sleep(:infinity)
     end},
    id: :ashbatch_livebook_demo_owner,
    restart: :temporary
  )

{:ok, _pid} = Supervisor.start_child(AshBatchSpike.Supervisor, child)
