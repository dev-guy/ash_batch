defmodule AshBatch.Demo.PublicDemo do
  use Plug.Router

  alias AshBatch.Demo.{ReactPublic, Repo}
  alias Ecto.Adapters.SQL

  @path "/try-ashbatch"
  @daily_cap 24
  @total_cap 160
  @body """
  <h1>Try AshBatch</h1>
  <p>Run a real batch against three synthetic to-dos. It deletes two, keeps one, and reads the deleted titles back from the saved results.</p>
  <ol>
    <li>Selected: Call Fred</li>
    <li>Selected: File the report</li>
    <li>Not selected: Keep this one</li>
  </ol>
  <form method="post" action="/try-ashbatch"><button type="submit">Run the demo</button></form>
  <small>Shared trial demo. No login required. Runs are limited.</small>
  """

  plug(:match)
  plug(:dispatch)

  get "/" do
    conn |> put_resp_header("location", @path) |> send_resp(302, "")
  end

  get "/public/health" do
    conn |> put_resp_content_type("text/plain") |> send_resp(200, "ashbatch-public-demo")
  end

  get "/try-ashbatch" do
    page(conn, 200, @body <> ~s(<p><a href="/react-demo">Try the interactive React demo</a></p>))
  end

  post "/try-ashbatch" do
    if origin_allowed?(conn) do
      case :global.trans({{__MODULE__, :run}, self()}, &run_if_allowed/0, [node()], 0) do
        :ok ->
          page(conn, 200, """
          <h1>Batch complete</h1>
          <ul><li><strong>Deleted:</strong> Call Fred</li><li><strong>Deleted:</strong> File the report</li><li><strong>Still in the database:</strong> Keep this one</li></ul>
          <p>The two deleted titles came from the batch results, after the original rows were gone.</p>
          <a href="/try-ashbatch">Back to the demo</a>
          """)

        :limited ->
          page(
            conn,
            429,
            "<h1>Demo limit reached</h1><p>The shared trial has a run limit. You can still read the example.</p><a href='/try-ashbatch'>Back to the demo</a>"
          )

        :aborted ->
          page(conn, 429, "<h1>Another run is in progress</h1><p>Try again in a moment.</p>")

        :error ->
          page(
            conn,
            503,
            "<h1>The demo could not finish</h1><p>No result is being claimed. Try again later.</p>"
          )
      end
    else
      page(
        conn,
        403,
        "<h1>Open the demo page to run it</h1><a href='/try-ashbatch'>Open the demo</a>"
      )
    end
  end

  get "/react-demo" do
    ReactPublic.page(conn)
  end

  get "/react-demo/ashbatch-article.md" do
    ReactPublic.article(conn)
  end

  get "/react-demo/assets/:name" do
    ReactPublic.asset(conn, name)
  end

  get "/react-demo/session" do
    ReactPublic.current_session(conn)
  end

  post "/react-demo/session" do
    ReactPublic.session(conn)
  end

  post "/rpc/run" do
    ReactPublic.rpc(conn)
  end

  match _ do
    page(conn, 404, "<h1>Page not found</h1>")
  end

  def prepare! do
    SQL.query!(Repo, """
    CREATE TABLE IF NOT EXISTS ashbatch_public_trial_budget (
      id integer PRIMARY KEY CHECK (id = 1),
      day date NOT NULL,
      runs_today integer NOT NULL,
      runs_total integer NOT NULL
    )
    """)

    ReactPublic.prepare!()
    path = "examples/railway/ashbatch.livemd"
    cells = Regex.scan(~r/```elixir\n(.*?)\n```/s, File.read!(path), capture: :all_but_first)
    4 = length(cells)
    source = Enum.map_join(cells, "\n\n", fn [cell] -> cell end)
    :persistent_term.put({__MODULE__, :source}, source)
  end

  defp origin_allowed?(conn) do
    origin = Application.fetch_env!(:ash_batch_spike, :public_demo_origin)
    Plug.Conn.get_req_header(conn, "origin") == [origin]
  end

  def take_budget do
    case SQL.query!(
           Repo,
           """
           INSERT INTO ashbatch_public_trial_budget AS b (id, day, runs_today, runs_total)
           VALUES (1, timezone('UTC', now())::date, 1, 1)
           ON CONFLICT (id) DO UPDATE
           SET day = EXCLUDED.day,
               runs_today = CASE WHEN b.day = EXCLUDED.day THEN b.runs_today + 1 ELSE 1 END,
               runs_total = b.runs_total + 1
           WHERE b.runs_total < $1 AND (b.day <> EXCLUDED.day OR b.runs_today < $2)
           RETURNING runs_total
           """,
           [@total_cap, @daily_cap]
         ) do
      %{num_rows: 0} ->
        :limited

      %{num_rows: 1} ->
        :ok
    end
  end

  defp run_if_allowed do
    case take_budget() do
      :limited ->
        :limited

      :ok ->
        source = :persistent_term.get({__MODULE__, :source})

        {%{deleted: ["Call Fred", "File the report"], untouched: "Keep this one"}, _} =
          Code.eval_string(source, [], file: "examples/railway/ashbatch.livemd")

        :ok
    end
  rescue
    _ -> :error
  end

  defp page(conn, status, body) do
    conn
    |> put_resp_header("cache-control", "no-store")
    |> put_resp_header("x-content-type-options", "nosniff")
    # Preserve Origin on same-site form submissions without leaking cross-site referrers.
    |> put_resp_header("referrer-policy", "same-origin")
    |> put_resp_header(
      "content-security-policy",
      "default-src 'none'; style-src 'unsafe-inline'; form-action 'self'; frame-ancestors 'none'; base-uri 'none'"
    )
    |> put_resp_content_type("text/html")
    |> send_resp(status, """
    <!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
    <title>AshBatch demo</title><style>
    :root{color-scheme:light dark}body{font:1.05rem/1.65 system-ui,sans-serif;margin:0}
    main{max-width:42rem;margin:clamp(2rem,10vw,6rem) auto;padding:0 1.25rem}
    h1{font-size:clamp(2.2rem,8vw,3.4rem);line-height:1.1;margin:0 0 1rem}
    button{background:#1655b3;color:white;border:0;border-radius:.5rem;padding:.65rem 1rem;font:inherit;font-weight:650;cursor:pointer}
    button:focus-visible,a:focus-visible{outline:3px solid currentColor;outline-offset:3px}
    small{display:block;margin-top:1.15rem}
    </style><main>#{body}</main></html>
    """)
  end
end
