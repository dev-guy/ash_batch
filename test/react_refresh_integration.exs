# Run with MIX_ENV=test against a disposable PostgreSQL database.
import Plug.Conn
import Plug.Test
alias AshBatch.Demo.{ReactPublic, Repo, Server}
alias Ecto.Adapters.SQL

Server.boot()
ReactPublic.prepare!()

origin = "https://demo.example"
Application.put_env(:ash_batch_spike, :public_demo_origin, origin)
secret = :persistent_term.get({ReactPublic, :secret})
tenant = "react_demo"

sample = fn ->
  id = Ecto.UUID.generate()
  ReactPublic.seed_list!(id, "react:" <> id, tenant)
  id
end

insert_batch = fn list, state, submitted ->
  %{rows: [[id]]} =
    SQL.query!(
      Repo,
      """
      INSERT INTO ash_batches
        (id, tenant_id, owner_id, resource, action, state, submitted_at, inserted_at, updated_at)
      VALUES ($1::text::uuid, $2, $3, 'todo', 'delete', $4, $5, now(), now())
      RETURNING id::text
      """,
      [Ecto.UUID.generate(), tenant, "react:" <> list, state, submitted]
    )

  id
end

reload = fn list ->
  conn = conn(:get, "/react-demo/session") |> put_req_header("sec-fetch-site", "same-origin")

  conn =
    if list do
      put_req_cookie(conn, "ashbatch_demo_session", Plug.Crypto.MessageVerifier.sign(list, secret))
    else
      conn
    end

  conn = AshBatch.Demo.PublicDemo.call(conn, [])
  200 = conn.status
  Jason.decode!(conn.resp_body)
end

list = sample.()
other = sample.()
now = NaiveDateTime.utc_now()

_ = insert_batch.(list, "draft", nil)
other_batch = insert_batch.(other, "running", now)

%{"listId" => nil, "batchId" => nil, "deleteConcurrency" => 5} = reload.(nil)
Application.put_env(:ash_batch_spike, :public_demo_delete_concurrency, 3)
%{"listId" => ^list, "batchId" => nil, "deleteConcurrency" => 3} = reload.(list)
%{"listId" => ^other, "batchId" => ^other_batch} = reload.(other)

active = insert_batch.(list, "running", NaiveDateTime.add(now, -10, :second))
latest = insert_batch.(list, "completed", now)
%{"listId" => ^list, "batchId" => ^active} = reload.(list)

SQL.query!(Repo, "UPDATE ash_batches SET state = 'paused' WHERE id = $1::text::uuid", [active])
%{"listId" => ^list, "batchId" => ^active} = reload.(list)

SQL.query!(Repo, "UPDATE ash_batches SET state = 'cancelled' WHERE id = $1::text::uuid", [active])
%{"listId" => ^list, "batchId" => ^latest} = reload.(list)

SQL.query!(
  Repo,
  "UPDATE ashbatch_react_sessions SET expires_at = now() WHERE id = $1::text::uuid",
  [list]
)

%{"listId" => nil, "batchId" => nil} = reload.(list)

IO.puts("PASS: refresh finds the current batch without creating a sample or crossing scopes")
