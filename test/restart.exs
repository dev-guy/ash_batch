defmodule VerifyRepo do
  use Ecto.Repo, otp_app: :ashcheck, adapter: Ecto.Adapters.Postgres
end

database = System.fetch_env!("ASHBATCH_TEST_DB")

unless String.starts_with?(database, "ashbatch_spike_test"),
  do: raise("Use a disposable ashbatch_spike_test database")

Application.put_env(:ashcheck, VerifyRepo,
  hostname: "127.0.0.1",
  port: String.to_integer(System.get_env("PGPORT", "5432")),
  username: System.fetch_env!("PGUSER"),
  password: System.get_env("PGPASSWORD"),
  database: database,
  log: false
)

{:ok, _} = Application.ensure_all_started(:ecto_sql)
{:ok, _} = Application.ensure_all_started(:postgrex)
{:ok, _} = VerifyRepo.start_link()
Code.require_file("lib/ash_batch_spike/store.ex", Path.expand("..", __DIR__))
alias AshBatchSpike.Store

%{rows: [[id]]} =
  Ecto.Adapters.SQL.query!(VerifyRepo, "SELECT id::text FROM ash_batches")

[["succeeded", 1], ["unknown", 1]] = Enum.sort(Store.status(VerifyRepo, id).rows)
{:ok, []} = Store.claim(VerifyRepo, id, 10)

%{rows: [["succeeded"], ["unknown"]]} =
  Ecto.Adapters.SQL.query!(VerifyRepo, "SELECT state FROM ash_batch_item_attempts ORDER BY state")

IO.puts(
  "PASS: after PostgreSQL restart, the unknown item stayed unclaimable and the attempt outcome persisted"
)
