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
root = Path.expand("..", __DIR__)
Code.require_file("lib/ash_batch_spike/store.ex", root)
Ecto.Migrator.run(VerifyRepo, Path.join(root, "priv/repo/migrations"), :up, all: true)
alias AshBatchSpike.Store
%{rows: [[0]]} = Ecto.Adapters.SQL.query!(VerifyRepo, "SELECT count(*) FROM ash_batches")

{:ok, id} =
  Store.create(VerifyRepo, %{
    tenant_id: "t1",
    owner_id: "u1",
    resource: "Fixture",
    action: "archive"
  })

{:ok, 3} = Store.add_ids(VerifyRepo, id, [%{id: "a"}, %{id: "a"}, %{id: "b"}])
:ok = Store.submit(VerifyRepo, id)
{:error, :not_draft} = Store.add_ids(VerifyRepo, id, [%{id: "c"}])
{:ok, items} = Store.claim(VerifyRepo, id, 10, 120)
2 = length(items)
["a", "b"] = Enum.sort(Enum.map(items, & &1.key["id"]))
[first, second] = items
{:error, :stale_lease} = Store.finish(VerifyRepo, first.id, Ecto.UUID.generate(), :succeeded)
{:ok, :ok} = Store.finish(VerifyRepo, first.id, first.token, :succeeded)

Ecto.Adapters.SQL.query!(
  VerifyRepo,
  "UPDATE ash_batch_items SET lease_expires_at = now() - interval '1 second' WHERE id = $1::text::uuid",
  [second.id]
)

%{num_rows: 1} = Store.mark_expired_unknown(VerifyRepo)
{:ok, []} = Store.claim(VerifyRepo, id, 10)
{:error, :stale_lease} = Store.finish(VerifyRepo, second.id, second.token, :succeeded)
[["succeeded", 1], ["unknown", 1]] = Enum.sort(Store.status(VerifyRepo, id).rows)

IO.puts(
  "PASS: create, migrate, deduplicate, freeze, claim, finish, reject stale token, quarantine expired lease"
)
