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

{:error, :not_found} =
  ReactPublic.add_random_todos(id, %{id: "react:" <> Ecto.UUID.generate()}, tenant, 100)

{:error, :not_found} = ReactPublic.add_random_todos(id, actor, tenant, 101)

# Five concurrent bulk requests fill the remaining 488 slots without racing.
[88, 100, 100, 100, 100] =
  1..5
  |> Task.async_stream(fn _ -> ReactPublic.add_random_todos(id, actor, tenant, 100) end)
  |> Enum.map(fn {:ok, {:ok, count}} -> count end)
  |> Enum.sort()

{:ok, 0} = ReactPublic.add_random_todos(id, actor, tenant)

# Refill a second time after deletion, without reusing the deleted identities.
%{num_rows: 100} =
  SQL.query!(
    Repo,
    "DELETE FROM ash_batch_demo_todos WHERE list_id = $1::text::uuid AND number <= 100",
    [id]
  )

{:ok, 100} = ReactPublic.add_random_todos(id, actor, tenant, 100)

%{rows: [[500, 101, 600]]} =
  SQL.query!(
    Repo,
    """
    SELECT count(*), min(number), max(number) FROM ash_batch_demo_todos
    WHERE list_id = $1::text::uuid
    """,
    [id]
  )

{:ok, 0} = ReactPublic.add_random_todos(id, actor, tenant, 100)

IO.puts("PASS: scoped and bounded replenishment, including repeat refills after deletion")
