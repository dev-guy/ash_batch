# Run with MIX_ENV=test against a disposable PostgreSQL database.
alias AshBatch.Demo.{ReactPublic, Repo, Server}
alias Ecto.Adapters.SQL

Server.boot()
ReactPublic.prepare_lists!()

id = Ecto.UUID.generate()
owner = "react:" <> id
actor = %{id: owner}
tenant = "react_demo"

{:ok, :ok} = Repo.transaction(fn -> ReactPublic.seed_list!(id, owner, tenant) end)

{:error, :not_found} =
  ReactPublic.add_random_todos(id, %{id: "react:" <> Ecto.UUID.generate()}, tenant)

# Deleted identities must never be reused when the sample is replenished.
%{num_rows: 1} =
  SQL.query!(
    Repo,
    "DELETE FROM ash_batch_demo_todos WHERE list_id = $1::text::uuid AND number = 1",
    [id]
  )

counts =
  1..12
  |> Task.async_stream(fn _ -> ReactPublic.add_random_todos(id, actor, tenant) end,
    max_concurrency: 5
  )
  |> Enum.map(fn {:ok, {:ok, count}} -> count end)

48 = Enum.sum(counts)
{:ok, 0} = ReactPublic.add_random_todos(id, actor, tenant)

%{rows: [[59, 2, 60]]} =
  SQL.query!(
    Repo,
    """
    SELECT count(*), min(number), max(number) FROM ash_batch_demo_todos
    WHERE list_id = $1::text::uuid
    """,
    [id]
  )

IO.puts(
  "PASS: replenishment is scoped, bounded under concurrent adds, and never reuses deleted keys"
)
