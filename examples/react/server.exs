# Use only with the disposable local demo database. Never expose Demo.Rpc publicly.
alias AshBatch.Demo.{ReactPublic, Server}
Application.put_env(:ash_batch_spike, :demo_workers, 1)
Application.put_env(:ash_batch_spike, :interactive_demo_delay_ms, 1300)
Server.boot()

list = Ecto.UUID.generate()

Application.put_env(:ash_batch_spike, :interactive_demo_list, list)
ReactPublic.prepare_lists!()
ReactPublic.seed_list!(list, "alice", "demo")

{:ok, _} =
  Bandit.start_link(plug: AshBatch.Demo.Rpc, ip: {127, 0, 0, 1}, port: 4174, startup_log: false)

IO.puts("ASHBATCH_LIST_ID #{list}")
Process.sleep(:infinity)
