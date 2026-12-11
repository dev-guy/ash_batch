# Disposable local end-to-end server, not a deployable web application.
alias AshBatch.Demo.Server
Server.boot()
Server.verify_internal()
fixture = Ecto.UUID.generate()
Server.seed(fixture, 1, "Call Fred")
Server.seed(fixture, 2, "File the report")
Server.seed(fixture, 3, "Keep this one")
Server.seed(fixture, 4, "Bob only", "bob")

{:ok, listener} =
  Bandit.start_link(plug: AshBatch.Demo.Rpc, ip: {127, 0, 0, 1}, port: 0, startup_log: false)

{:ok, {_, port}} = ThousandIsland.listener_info(listener)
IO.puts("READY #{port} #{fixture}")
Process.sleep(:infinity)
