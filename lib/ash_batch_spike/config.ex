defmodule AshBatch.Scope do
  @moduledoc "Internal ledger actor constructed from an authenticated host scope."
  @enforce_keys [:id, :tenant_id]
  defstruct [:id, :tenant_id]
end

defmodule AshBatch.Identity do
  @moduledoc "Host callbacks. Reload must validate current actor and tenant membership."
  @callback identify(actor :: map(), tenant :: term()) ::
              {:ok, owner_id :: String.t(), tenant_id :: String.t()} | {:error, term()}
  @callback reload(owner_id :: String.t(), tenant_id :: String.t()) ::
              {:ok, actor :: map(), tenant :: term()} | {:error, term()}
end

defmodule AshBatch.Config do
  @moduledoc false
  def repo(_, _), do: repo()
  def repo, do: Application.fetch_env!(:ash_batch_spike, :repo)
  def oban, do: Application.get_env(:ash_batch_spike, :oban, Oban)
  def identity, do: Application.fetch_env!(:ash_batch_spike, :identity)

  def scope(opts) do
    with actor when is_map(actor) <- Keyword.get(opts, :actor),
         {:ok, owner, tenant} when is_binary(owner) and is_binary(tenant) <-
           identity().identify(actor, Keyword.get(opts, :tenant)),
         true <- owner != "" && tenant != "" do
      {:ok, %AshBatch.Scope{id: owner, tenant_id: tenant}}
    else
      _ -> {:error, :unauthorized}
    end
  end

  # Only modules in the host's configured domains are considered. The client
  # cannot select arbitrary modules or create new atoms by sending a string.
  def target(resource_key, action_key) do
    Enum.find_value(Application.get_env(:ash_batch_spike, :target_domains, []), fn domain ->
      Enum.find_value(Ash.Domain.Info.resources(domain), fn resource ->
        if Atom.to_string(resource) == resource_key do
          Enum.find_value(AshBatch.Extension.entries(resource), fn entry ->
            if Atom.to_string(entry.name) == action_key, do: {resource, domain, entry}
          end)
        end
      end)
    end)
  end
end

defmodule AshBatch.DeclarativeResolver do
  @moduledoc false
  @behaviour AshBatchSpike.Action
  alias AshBatch.Config

  @impl true
  def resolve(batch, _key) do
    with {resource, domain, entry} <- Config.target(batch.resource, batch.action),
         {:ok, actor, tenant} <- Config.identity().reload(batch.owner_id, batch.tenant_id),
         {:ok, owner_id, tenant_id} <- Config.identity().identify(actor, tenant),
         true <- owner_id == batch.owner_id and tenant_id == batch.tenant_id do
      {:ok,
       %{
         resource: resource,
         domain: domain,
         action: entry.name,
         actor: actor,
         tenant: tenant,
         input: batch.action_input,
         mode: entry.mode
       }}
    else
      _ -> {:error, :not_allowlisted_or_identity_unavailable}
    end
  end
end
