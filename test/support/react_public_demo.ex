defmodule AshBatch.Demo.ReactPublic do
  @moduledoc false
  import Plug.Conn
  alias AshBatch.Demo.{PublicDemo, Repo, Server}
  alias Ecto.Adapters.SQL

  @cookie "ashbatch_demo_session"
  @tenant "react_demo"
  @lifetime 7_200
  @item_cap 60
  @add_count 5
  @actions ~w(list_todos add_random_todos create_delete_batch add_to_delete_batch submit_delete_batch stop_delete_batch delete_batch_progress delete_batch_items)
  @titles [
    "Call Fred",
    "File the report",
    "Water the plants",
    "Return the library book",
    "Send the meeting notes",
    "Pack lunch",
    "Pick up coffee",
    "Order a notebook",
    "Book the dentist",
    "Clean the desk",
    "Archive old receipts",
    "Pay the power bill"
  ]
  @random_titles [
    "Label the storage boxes",
    "Sharpen the pencils",
    "Refill the bird feeder",
    "Wipe the kitchen counter",
    "Check the smoke alarm",
    "Pick up the dry cleaning",
    "Wash the water bottle",
    "Return the borrowed tools",
    "Sort the recycling",
    "Fold the laundry",
    "Back up the photos",
    "Sweep the porch",
    "Clean the coffee maker",
    "Buy a birthday card",
    "Make a grocery list",
    "Organize the bookmarks",
    "Put away the dishes",
    "Replace the batteries"
  ]
  @parser Plug.Parsers.init(parsers: [:json], json_decoder: Jason, length: 8192)

  def titles, do: @titles

  def prepare! do
    :persistent_term.put({__MODULE__, :secret}, :crypto.strong_rand_bytes(32))

    prepare_lists!()
  end

  def prepare_lists! do
    SQL.query!(Repo, """
    CREATE TABLE IF NOT EXISTS ashbatch_react_sessions (
      id uuid PRIMARY KEY, expires_at timestamptz NOT NULL, creates integer NOT NULL DEFAULT 0
    )
    """)

    SQL.query!(Repo, """
    ALTER TABLE ashbatch_react_sessions ADD COLUMN IF NOT EXISTS next_number integer NOT NULL DEFAULT 13
    """)

    :ok
  end

  def seed_list!(id, owner, tenant) do
    SQL.query!(
      Repo,
      """
      INSERT INTO ashbatch_react_sessions (id, expires_at, next_number)
      VALUES ($1::text::uuid, clock_timestamp() + ($2 * interval '1 second'), $3)
      """,
      [id, @lifetime, length(@titles) + 1]
    )

    Enum.each(Enum.with_index(@titles, 1), fn {title, number} ->
      Server.seed(id, number, title, owner, tenant)
    end)
  end

  def add_random_todos(id, %{id: actor}, tenant) do
    local? =
      tenant == "demo" and actor == "alice" and
        Application.get_env(:ash_batch_spike, :interactive_demo_list) == id

    if local? or (tenant == @tenant and actor == owner(id)) do
      Repo.transaction(fn ->
        case SQL.query!(
               Repo,
               """
               SELECT next_number FROM ashbatch_react_sessions
               WHERE id = $1::text::uuid AND expires_at > clock_timestamp()
               FOR UPDATE
               """,
               [id]
             ).rows do
          [[first]] ->
            count = max(0, min(@add_count, @item_cap + 1 - first))

            if count > 0 do
              @random_titles
              |> Enum.take_random(count)
              |> Enum.with_index(first)
              |> Enum.each(fn {title, number} ->
                Server.seed(id, number, title, actor, tenant)
              end)

              SQL.query!(
                Repo,
                """
                UPDATE ashbatch_react_sessions SET next_number = $2 WHERE id = $1::text::uuid
                """,
                [id, first + count]
              )
            end

            count

          [] ->
            Repo.rollback(:sample_expired)
        end
      end)
    else
      {:error, :not_found}
    end
  end

  def add_random_todos(_, _, _), do: {:error, :not_found}

  def page(conn) do
    conn
    |> header()
    |> put_resp_header(
      "content-security-policy",
      "default-src 'none'; script-src 'self'; style-src 'self'; connect-src 'self'; base-uri 'none'; frame-ancestors 'none'"
    )
    |> put_resp_content_type("text/html")
    |> send_file(200, Path.join(dist(), "index.html"))
  end

  def asset(conn, name) do
    path = Path.join([dist(), "assets", name])

    if Regex.match?(~r/\A[a-zA-Z0-9_-]+\.(js|css)\z/, name) and File.regular?(path) do
      type = if String.ends_with?(name, ".js"), do: "text/javascript", else: "text/css"

      conn
      |> put_resp_header("x-content-type-options", "nosniff")
      |> put_resp_header("cache-control", "public, max-age=86400, immutable")
      |> put_resp_content_type(type)
      |> send_file(200, path)
    else
      send_resp(conn, 404, "Not found")
    end
  end

  def session(conn) do
    if same_origin?(conn) do
      case read_id(conn) do
        {:ok, id} -> json(conn, 200, %{listId: id})
        :error -> create_session(conn)
      end
    else
      json(conn, 403, %{error: "Open the demo directly to start it."})
    end
  end

  def rpc(conn) do
    with true <- same_origin?(conn),
         {:ok, id} <- read_id(conn) do
      conn = Plug.Parsers.call(conn, @parser)

      with %{"action" => action} = params when action in @actions <- conn.body_params,
           {:ok, inputs} <- validated_inputs(action, params["input"], id),
           true <- allow_create?(action, id) do
        owner = owner(id)

        scoped =
          conn
          |> Ash.PlugHelpers.set_actor(%{id: owner, tenants: [@tenant]})
          |> Ash.PlugHelpers.set_tenant(@tenant)

        # Each public action has a fixed result shape; no caller-supplied query, tenant or projection.
        params = %{"action" => action, "input" => inputs} |> select_fields(action)
        json(conn, 200, AshTypescript.Rpc.run_action(:ash_batch_spike, scoped, params))
      else
        _ ->
          json(conn, 400, %{error: "The demo request is invalid or the sample limit was reached."})
      end
    else
      _ -> json(conn, 403, %{error: "Open a sample list first."})
    end
  rescue
    _ in [
      Plug.Parsers.RequestTooLargeError,
      Plug.Parsers.ParseError,
      Plug.Parsers.UnsupportedMediaTypeError
    ] ->
      json(conn, 400, %{error: "Invalid request body."})
  end

  defp create_session(conn) do
    id = Ecto.UUID.generate()

    case Repo.transaction(fn ->
           if PublicDemo.take_budget() != :ok, do: Repo.rollback(:limited)

           seed_list!(id, owner(id), @tenant)
         end) do
      {:ok, :ok} ->
        conn
        |> put_resp_cookie(@cookie, Plug.Crypto.MessageVerifier.sign(id, secret()),
          http_only: true,
          same_site: "Strict",
          secure: true,
          max_age: @lifetime,
          path: "/"
        )
        |> json(200, %{listId: id})

      {:error, :limited} ->
        json(conn, 429, %{
          error: "The shared trial has reached its sample limit. Try again later."
        })
    end
  end

  defp read_id(conn) do
    with raw when is_binary(raw) and byte_size(raw) < 180 <-
           fetch_cookies(conn).req_cookies[@cookie],
         {:ok, id} <- Plug.Crypto.MessageVerifier.verify(raw, secret()),
         {:ok, ^id} <- Ecto.UUID.cast(id),
         %{num_rows: 1} <-
           SQL.query!(
             Repo,
             """
             SELECT 1 FROM ashbatch_react_sessions WHERE id = $1::text::uuid AND expires_at > clock_timestamp()
             """,
             [id]
           ) do
      {:ok, id}
    else
      _ -> :error
    end
  end

  defp allow_create?("create_delete_batch", id) do
    SQL.query!(
      Repo,
      """
      UPDATE ashbatch_react_sessions SET creates = creates + 1
      WHERE id = $1::text::uuid AND creates < $2 AND expires_at > clock_timestamp()
      """,
      [id, @item_cap]
    ).num_rows == 1
  end

  defp allow_create?(_, _), do: true

  defp validated_inputs(action, _, _) when action in ~w(list_todos create_delete_batch),
    do: {:ok, %{}}

  defp validated_inputs("add_random_todos", %{"listId" => list}, list),
    do: {:ok, %{"listId" => list}}

  defp validated_inputs("add_random_todos", _, _), do: :error

  defp validated_inputs(action, %{"batchId" => id} = input, list) do
    with {:ok, ^id} <- Ecto.UUID.cast(id) do
      case action do
        "add_to_delete_batch" ->
          with refs when is_list(refs) and length(refs) in 1..@item_cap <- input["references"],
               true <- Enum.all?(refs, &valid_ref?(&1, list)) do
            {:ok,
             %{
               "batchId" => id,
               "references" => Enum.map(refs, &Map.take(&1, ["listId", "number"]))
             }}
          else
            _ -> :error
          end

        "delete_batch_items" ->
          {:ok, %{"batchId" => id, "limit" => @item_cap}}

        _ ->
          {:ok, %{"batchId" => id}}
      end
    end
  end

  defp validated_inputs(_, _, _), do: :error

  defp valid_ref?(%{"listId" => list, "number" => i}, list)
       when is_integer(i) and i in 1..@item_cap,
       do: true

  defp valid_ref?(_, _), do: false

  defp select_fields(params, "list_todos"),
    do: Map.merge(params, %{"fields" => ~w(listId number title), "sort" => "number"})

  defp select_fields(params, "delete_batch_progress"),
    do:
      Map.put(
        params,
        "fields",
        ~w(state total pending running succeeded failed unknown skipped blocked)
      )

  defp select_fields(params, "delete_batch_items"),
    do: Map.put(params, "fields", [%{"items" => ~w(id state snapshot lastErrorCode)}])

  defp select_fields(params, action) when action in ~w(add_to_delete_batch add_random_todos),
    do: params

  defp select_fields(params, _), do: Map.put(params, "fields", ["id"])

  defp owner(id), do: "react:" <> id
  defp dist, do: Path.expand("examples/react/dist")
  defp secret, do: :persistent_term.get({__MODULE__, :secret})

  defp same_origin?(conn) do
    expected = Application.fetch_env!(:ash_batch_spike, :public_demo_origin)

    case get_req_header(conn, "origin") do
      [^expected] ->
        true

      origin when origin in [[], ["null"]] ->
        get_req_header(conn, "sec-fetch-site") == ["same-origin"]

      _ ->
        false
    end
  end

  defp header(conn) do
    conn
    |> put_resp_header("x-content-type-options", "nosniff")
    |> put_resp_header("referrer-policy", "same-origin")
    |> put_resp_header("cache-control", "no-store")
  end

  defp json(conn, status, data) do
    conn
    |> header()
    |> put_resp_content_type("application/json")
    |> send_resp(status, Jason.encode!(data))
  end
end
