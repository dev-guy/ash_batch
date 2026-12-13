defmodule AshBatch.Demo.Repo do
  use AshPostgres.Repo, otp_app: :ash_batch_spike
  def installed_extensions, do: ["ash-functions"]
  def min_pg_version, do: %Version{major: 16, minor: 0, patch: 0}
end

defmodule AshBatch.Demo.Identity do
  @behaviour AshBatch.Identity

  @impl true
  def identify(%{id: id, tenants: tenants}, tenant) when is_binary(tenant) do
    if tenant in tenants, do: {:ok, id, tenant}, else: {:error, :tenant_denied}
  end

  def identify(_, _), do: {:error, :unauthenticated}

  @impl true
  def reload(id, tenant) when id in ["alice", "bob"] and tenant in ["demo", "other"] do
    # A real host would reload current membership from its trusted identity store.
    if :persistent_term.get({__MODULE__, id}, true),
      do: {:ok, %{id: id, tenants: ["demo", "other"]}, tenant},
      else: {:error, :not_authorized}
  end

  def reload("react:" <> key = id, "react_demo") do
    case Ecto.UUID.cast(key) do
      {:ok, ^key} -> {:ok, %{id: id, tenants: ["react_demo"]}, "react_demo"}
      :error -> {:error, :not_authorized}
    end
  end

  def reload(_, _), do: {:error, :not_authorized}
end

defmodule AshBatch.Demo.Todo do
  use Ash.Resource,
    otp_app: :ash_batch_spike,
    domain: AshBatch.Demo.Domain,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    extensions: [AshBatch.Extension, AshTypescript.Resource]

  postgres do
    table("ash_batch_demo_todos")
    repo(AshBatch.Demo.Repo)
  end

  typescript do
    type_name("Todo")
  end

  multitenancy do
    strategy(:attribute)
    attribute(:tenant_id)
  end

  attributes do
    attribute(:list_id, :uuid, primary_key?: true, allow_nil?: false, public?: true)
    attribute(:number, :integer, primary_key?: true, allow_nil?: false, public?: true)
    attribute(:tenant_id, :string, allow_nil?: false)
    attribute(:owner_id, :string, allow_nil?: false)
    attribute(:title, :string, allow_nil?: false, public?: true)
    attribute(:slug, :string, allow_nil?: false, public?: true)
    attribute(:note, :string, sensitive?: true)
  end

  identities do
    identity(:list_slug, [:list_id, :slug])
  end

  ash_batch do
    action(:delete, mode: :transactional, snapshot: [:title], identities: [:list_slug])
  end

  actions do
    defaults([:read, :destroy])

    read :demo_offset_page do
      argument(:list_id, :uuid, allow_nil?: false)
      argument(:search, :string, constraints: [max_length: 100])

      filter expr(
               list_id == ^arg(:list_id) and
                 (is_nil(^arg(:search)) or
                    contains(string_downcase(title), string_downcase(^arg(:search))))
             )

      prepare build(sort: [:number])
      pagination(offset?: true, countable: :by_default, default_limit: 25, max_page_size: 25)
    end

    destroy :delete do
      require_atomic?(false)

      change(fn changeset, _ ->
        Ash.Changeset.before_action(changeset, fn changeset ->
          case Application.get_env(:ash_batch_spike, :interactive_demo_delay_ms) do
            delay when is_integer(delay) -> Process.sleep(delay)
            {tenant, delay} when tenant == changeset.tenant -> Process.sleep(delay)
            _ -> :ok
          end

          changeset
        end)
      end)
    end

    action :add_random_todos, :integer do
      argument(:list_id, :uuid, allow_nil?: false)
      argument(:count, :integer, allow_nil?: false, default: 5)

      run(fn input, ctx ->
        result(
          AshBatch.Demo.ReactPublic.add_random_todos(
            input.arguments.list_id,
            ctx.actor,
            ctx.tenant,
            input.arguments.count
          )
        )
      end)
    end

    action :create_delete_batch, :struct do
      constraints(instance_of: AshBatch.Batch)
      run(fn _, ctx -> result(AshBatch.create(__MODULE__, :delete, options(ctx))) end)
    end

    action :add_to_delete_batch, :integer do
      argument(:batch_id, :uuid, allow_nil?: false)

      argument(:references, {:array, :map},
        allow_nil?: false,
        constraints: [
          min_length: 1,
          max_length: 500,
          items: [
            fields: [
              list_id: [type: :uuid, allow_nil?: false],
              number: [type: :integer, allow_nil?: false]
            ]
          ]
        ]
      )

      run(fn input, ctx ->
        on_delete_batch(input, ctx, fn batch, opts ->
          AshBatch.add(batch, input.arguments.references, opts)
        end)
      end)
    end

    action :remove_from_delete_batch, :integer do
      argument(:batch_id, :uuid, allow_nil?: false)

      argument(:references, {:array, :map},
        allow_nil?: false,
        constraints: [
          min_length: 1,
          max_length: 500,
          items: [
            fields: [
              list_id: [type: :uuid, allow_nil?: false],
              number: [type: :integer, allow_nil?: false]
            ]
          ]
        ]
      )

      run(fn input, ctx ->
        on_delete_batch(input, ctx, fn batch, opts ->
          AshBatch.remove(batch, input.arguments.references, opts)
        end)
      end)
    end

    action :submit_delete_batch, :struct do
      constraints(instance_of: AshBatch.Batch)
      argument(:batch_id, :uuid, allow_nil?: false)
      run(fn input, ctx -> on_delete_batch(input, ctx, &AshBatch.submit/2) end)
    end

    action :stop_delete_batch, :struct do
      constraints(instance_of: AshBatch.Batch)
      argument(:batch_id, :uuid, allow_nil?: false)
      run(fn input, ctx -> on_delete_batch(input, ctx, &AshBatch.stop/2) end)
    end

    action :delete_batch_progress, :map do
      constraints(
        fields: [
          state: [type: :string, allow_nil?: false],
          total: [type: :integer, allow_nil?: false],
          pending: [type: :integer, allow_nil?: false],
          running: [type: :integer, allow_nil?: false],
          succeeded: [type: :integer, allow_nil?: false],
          failed: [type: :integer, allow_nil?: false],
          unknown: [type: :integer, allow_nil?: false],
          blocked: [type: :integer, allow_nil?: false],
          skipped: [type: :integer, allow_nil?: false]
        ]
      )

      argument(:batch_id, :uuid, allow_nil?: false)

      run(fn input, ctx ->
        on_delete_batch(input, ctx, fn batch, _opts ->
          {:ok,
           Map.take(batch, [
             :state,
             :total,
             :pending,
             :running,
             :succeeded,
             :failed,
             :unknown,
             :blocked,
             :skipped
           ])}
        end)
      end)
    end

    action :delete_batch_items, :map do
      constraints(
        fields: [
          items: [
            type: {:array, :struct},
            constraints: [items: [instance_of: AshBatch.BatchItem]],
            allow_nil?: false
          ],
          after: [type: :string]
        ]
      )

      argument(:batch_id, :uuid, allow_nil?: false)
      argument(:state, :string)
      argument(:after, :string)
      argument(:limit, :integer, default: 25)

      run(fn input, ctx ->
        args = input.arguments

        on_delete_batch(input, ctx, fn batch, opts ->
          opts = opts ++ [state: args[:state], after: args[:after], limit: args.limit]

          case AshBatch.items(batch, opts) do
            {:ok, page} ->
              next = if page.more?, do: List.last(page.results).__metadata__.keyset
              {:ok, %{items: page.results, after: next}}

            error ->
              error
          end
        end)
      end)
    end
  end

  policies do
    policy action_type([:read, :destroy]) do
      authorize_if(expr(owner_id == ^actor(:id)))
    end

    policy action_type(:action) do
      authorize_if(actor_present())
    end
  end

  defp on_delete_batch(input, ctx, fun) do
    opts = options(ctx)

    with {:ok, %{resource: resource, action: "delete"} = batch} <-
           AshBatch.get(input.arguments.batch_id, opts),
         true <- resource == Atom.to_string(__MODULE__) do
      result(fun.(batch, opts))
    else
      _ -> result({:error, :not_found})
    end
  end

  defp options(ctx), do: [actor: ctx.actor, tenant: ctx.tenant]
  defp result({:error, code}) when is_atom(code), do: {:error, Atom.to_string(code)}
  defp result({:error, {:submitted, :not_draft}}), do: {:error, "not_draft"}
  defp result({:error, _}), do: {:error, "batch_operation_failed"}
  defp result(ok), do: ok
end

defmodule AshBatch.Demo.Domain do
  use Ash.Domain, otp_app: :ash_batch_spike, extensions: [AshTypescript.Rpc]

  resources do
    resource(AshBatch.Demo.Todo)
  end

  typescript_rpc do
    resource AshBatch.Demo.Todo do
      rpc_action(:list_todos, :read)
      rpc_action(:list_demo_todo_page, :demo_offset_page)
      rpc_action(:add_random_todos, :add_random_todos)
      rpc_action(:create_delete_batch, :create_delete_batch)
      rpc_action(:add_to_delete_batch, :add_to_delete_batch)
      rpc_action(:remove_from_delete_batch, :remove_from_delete_batch)
      rpc_action(:submit_delete_batch, :submit_delete_batch)
      rpc_action(:stop_delete_batch, :stop_delete_batch)
      rpc_action(:delete_batch_progress, :delete_batch_progress)
      rpc_action(:delete_batch_items, :delete_batch_items)
    end
  end
end

defmodule AshBatch.Demo.Manifest do
  use AshTypescript.Manifest, otp_app: :ash_batch_spike
end
