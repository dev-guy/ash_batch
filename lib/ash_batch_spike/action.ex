defmodule AshBatchSpike.Action do
  @moduledoc """
  Resolve an explicitly allowlisted Ash action and rehydrate the current actor
  and tenant. No module, atom, credentials or actor struct comes from jobs.
  """
  @type target :: %{
          required(:resource) => module(),
          required(:domain) => module(),
          required(:action) => atom(),
          required(:actor) => struct() | map(),
          required(:tenant) => term(),
          optional(:input) => map(),
          optional(:mode) => :conservative | :transactional
        }

  @callback resolve(batch :: map(), item_key :: map()) :: {:ok, target()} | {:error, term()}

  def resolve(resolver, batch, key) do
    with {:ok,
          %{resource: resource, domain: domain, action: name, actor: actor, tenant: _} = target}
         when is_atom(resource) and is_atom(domain) and is_atom(name) and is_map(actor) <-
           resolver.resolve(batch, key),
         %{type: type} when type in [:update, :destroy] <-
           Ash.Resource.Info.action(resource, name),
         {:ok, pk} <- AshBatch.Reference.primary_key(resource, key) do
      {:ok, Map.merge(target, %{type: type, pk: pk})}
    else
      _ -> {:error, "target_unavailable"}
    end
  end

  def perform(target) do
    opts = [actor: target.actor, tenant: target.tenant, domain: target.domain, authorize?: true]

    with {:ok, %{} = record} <- Ash.get(target.resource, target.pk, opts) do
      execute(target, record, opts)
    else
      _ -> {:failed, "record_unavailable"}
    end
  end

  defp execute(%{type: type} = target, record, opts) do
    input = Map.get(target, :input, %{})

    changeset =
      case type do
        :update -> Ash.Changeset.for_update(record, target.action, input, opts)
        :destroy -> Ash.Changeset.for_destroy(record, target.action, input, opts)
      end

    if changeset.valid? do
      case type do
        :update -> Ash.update(changeset, opts)
        :destroy -> Ash.destroy(changeset, opts)
      end
      |> outcome()
    else
      {:failed, "invalid_input"}
    end
  end

  defp outcome(:ok), do: :succeeded
  defp outcome({:ok, _}), do: :succeeded
  defp outcome({:error, _}), do: {:error, "ash_action_error"}
end
