defmodule AshBatch do
  @moduledoc """
  Build a draft from explicit records or keys, then freeze it and enqueue
  background work. Reads enforce ownership and tenant independently of target actions.
  """
  require Ash.Query
  alias AshBatch.{Batch, BatchItem, Config, Reference}
  alias AshBatchSpike.{ExecutionStore, Runner, Store}

  @counts [:total, :pending, :running, :succeeded, :failed, :unknown, :skipped, :blocked]
  @states ~w(pending leased succeeded failed unknown skipped blocked)
  @max_refs 500

  def create(resource, action, opts) when is_atom(resource) and is_atom(action) do
    resource_key = Atom.to_string(resource)
    action_key = Atom.to_string(action)

    with {:ok, scope} <- Config.scope(opts),
         {^resource, _, _} <-
           Config.target(resource_key, action_key) || {:error, :not_allowlisted},
         {:ok, input} <- action_input(resource, action, Keyword.get(opts, :input, %{})),
         {:ok, id} <-
           Store.create(Config.repo(), %{
             tenant_id: scope.tenant_id,
             owner_id: scope.id,
             resource: resource_key,
             action: action_key,
             input: input
           }) do
      get(id, opts)
    end
  end

  def add(batch, references, opts), do: edit(batch, references, :add, opts)
  def remove(batch, references, opts), do: edit(batch, references, :remove, opts)

  def submit(batch, opts) do
    with {:ok, scope} <- Config.scope(opts),
         {:ok, stored} <- owned(batch, scope),
         {_, _, _} <- Config.target(stored.resource, stored.action) || {:error, :not_allowlisted},
         {:ok, _job} <- Runner.submit(Config.oban(), stored.id, scope.tenant_id, scope.id) do
      get(stored.id, opts)
    end
  end

  @doc "Skip pending items. Already claimed work may finish; there is no rollback."
  def stop(batch, opts) do
    with {:ok, scope} <- Config.scope(opts),
         {:ok, stored} <- owned(batch, scope),
         {:ok, :ok} <- Store.stop(Config.repo(), stored.id, scope.tenant_id, scope.id),
         {:ok, :ok} <- ExecutionStore.refresh_batch(Config.repo(), stored.id) do
      get(stored.id, opts)
    end
  end

  def get(batch, opts) do
    with {:ok, scope} <- Config.scope(opts),
         {:ok, id} <- batch_id(batch),
         {:ok, %Batch{} = result} <-
           Ash.get(Batch, id,
             actor: scope,
             authorize?: true,
             load: @counts,
             not_found_error?: false
           ) do
      {:ok, result}
    else
      {:ok, nil} -> {:error, :not_found}
      error -> error
    end
  end

  @doc "Return one keyset page. Use the last result's keyset as `:after` for the next page."
  def items(batch, opts) do
    state = Keyword.get(opts, :state)
    state = if state == "running", do: "leased", else: state
    limit = Keyword.get(opts, :limit, 25)
    after_key = Keyword.get(opts, :after)

    with {:ok, scope} <- Config.scope(opts),
         {:ok, stored} <- owned(batch, scope),
         true <-
           (is_nil(state) or state in @states) and is_integer(limit) and limit in 1..100 and
             (is_nil(after_key) or (is_binary(after_key) and byte_size(after_key) <= 2048)) do
      query = Ash.Query.filter(BatchItem, batch_id == ^stored.id)
      query = if state, do: Ash.Query.filter(query, state == ^state), else: query
      page = if after_key, do: [limit: limit, after: after_key], else: [limit: limit]
      Ash.read(query, action: :page, actor: scope, authorize?: true, page: page)
    else
      false -> {:error, :invalid_page}
      error -> error
    end
  end

  defp edit(batch, refs, mode, opts) when is_list(refs) and length(refs) <= @max_refs do
    with {:ok, scope} <- Config.scope(opts),
         {:ok, stored} <- owned(batch, scope),
         {resource, domain, entry} <-
           Config.target(stored.resource, stored.action) || {:error, :not_allowlisted},
         {:ok, entries} <- collect(resource, domain, entry, refs, mode, opts) do
      Store.edit(Config.repo(), stored.id, scope, mode, entries)
    end
  end

  defp edit(_, _, _, _), do: {:error, :invalid_references}

  defp collect(resource, domain, entry, refs, mode, opts) do
    ash_opts = [
      domain: domain,
      actor: Keyword.fetch!(opts, :actor),
      tenant: Keyword.get(opts, :tenant),
      authorize?: true
    ]

    refs
    |> Enum.reduce_while({:ok, []}, fn ref, {:ok, acc} ->
      case Reference.resolve(resource, entry, ref, mode, ash_opts) do
        {:ok, item} -> {:cont, {:ok, [item | acc]}}
        error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, items} -> {:ok, Enum.reverse(items)}
      error -> error
    end
  end

  defp owned(batch, scope) do
    with {:ok, id} <- batch_id(batch),
         {:ok, %{owner_id: owner, tenant_id: tenant} = stored}
         when owner == scope.id and tenant == scope.tenant_id <-
           ExecutionStore.batch(Config.repo(), id) do
      {:ok, stored}
    else
      {:error, :invalid_id} = error -> error
      _ -> {:error, :not_found}
    end
  end

  defp batch_id(%Batch{id: id}), do: batch_id(id)

  defp batch_id(value) do
    case Ecto.UUID.cast(value) do
      {:ok, id} -> {:ok, id}
      :error -> {:error, :invalid_id}
    end
  end

  defp action_input(resource, action, input) when is_map(input) and not is_struct(input) do
    action = Ash.Resource.Info.action(resource, action)

    allowed =
      Enum.map(
        List.wrap(action.accept) ++ Enum.map(action.arguments, & &1.name),
        &Atom.to_string/1
      )

    with true <- Enum.all?(Map.keys(input), &(is_binary(&1) or is_atom(&1))),
         names <- Enum.map(Map.keys(input), &to_string/1),
         true <- Enum.uniq(names) == names and Enum.all?(names, &(&1 in allowed)),
         {:ok, json} when byte_size(json) <= 16_384 <- Jason.encode(input),
         {:ok, decoded} <- Jason.decode(json) do
      {:ok, decoded}
    else
      _ -> {:error, :invalid_action_input}
    end
  end

  defp action_input(_, _, _), do: {:error, :invalid_action_input}
end
