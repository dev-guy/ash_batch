defmodule AshBatch.Domain do
  @moduledoc "Ash interface to the shared durable batch ledger."
  use Ash.Domain,
    otp_app: :ash_batch_spike,
    validate_config_inclusion?: false,
    extensions: [AshTypescript.Rpc]

  typescript_rpc do
    resource(AshBatch.Batch)
    resource(AshBatch.BatchItem)
  end

  resources do
    resource(AshBatch.Batch)
    resource(AshBatch.BatchItem)
  end
end

defmodule AshBatch.Batch do
  @moduledoc "A single target resource and action with frozen membership after submission."
  use Ash.Resource,
    otp_app: :ash_batch_spike,
    domain: AshBatch.Domain,
    authorizers: [Ash.Policy.Authorizer],
    data_layer: AshPostgres.DataLayer,
    extensions: [AshTypescript.Resource]

  typescript do
    type_name("Batch")
  end

  postgres do
    table("ash_batches")
    repo(&AshBatch.Config.repo/2)
    migrate?(false)
  end

  attributes do
    uuid_primary_key(:id)
    attribute(:owner_id, :string, allow_nil?: false)
    attribute(:tenant_id, :string, allow_nil?: false)
    attribute(:resource, :string, public?: true, allow_nil?: false)
    attribute(:action, :string, public?: true, allow_nil?: false)
    attribute(:state, :string, public?: true, allow_nil?: false)
    attribute(:submitted_at, :utc_datetime_usec, public?: true)
    attribute(:finished_at, :utc_datetime_usec, public?: true)
    create_timestamp(:inserted_at, public?: true)
    update_timestamp(:updated_at, public?: true)
  end

  relationships do
    has_many :items, AshBatch.BatchItem do
      destination_attribute(:batch_id)
    end
  end

  aggregates do
    count(:total, :items, public?: true)

    for {name, state} <- [
          pending: "pending",
          running: "leased",
          succeeded: "succeeded",
          failed: "failed",
          unknown: "unknown",
          skipped: "skipped",
          blocked: "blocked"
        ] do
      count name, :items do
        public?(true)
        filter(expr(state == ^state))
      end
    end
  end

  actions do
    defaults([:read])
  end

  policies do
    policy action_type(:read) do
      authorize_if(expr(owner_id == ^actor(:id) and tenant_id == ^actor(:tenant_id)))
    end
  end
end

defmodule AshBatch.BatchItem do
  @moduledoc "A stored target key, an optional display snapshot, and a durable outcome."
  use Ash.Resource,
    otp_app: :ash_batch_spike,
    domain: AshBatch.Domain,
    authorizers: [Ash.Policy.Authorizer],
    data_layer: AshPostgres.DataLayer,
    extensions: [AshTypescript.Resource]

  typescript do
    type_name("BatchItem")
  end

  postgres do
    table("ash_batch_items")
    repo(&AshBatch.Config.repo/2)
    migrate?(false)
  end

  attributes do
    uuid_primary_key(:id)
    attribute(:resource_key, :map, public?: true, allow_nil?: false)
    attribute(:snapshot, :map, public?: true)
    attribute(:state, :string, public?: true, allow_nil?: false)
    attribute(:last_error_code, :string, public?: true)
    attribute(:attempt_count, :integer, public?: true, allow_nil?: false)
    attribute(:started_at, :utc_datetime_usec, public?: true)
    attribute(:finished_at, :utc_datetime_usec, public?: true)
    create_timestamp(:inserted_at, public?: true)
    update_timestamp(:updated_at, public?: true)
  end

  relationships do
    belongs_to(:batch, AshBatch.Batch, allow_nil?: false, attribute_public?: true)
  end

  actions do
    defaults([:read])

    read :page do
      prepare(build(sort: [inserted_at: :asc, id: :asc]))
      pagination(keyset?: true, offset?: true, default_limit: 25, max_page_size: 100)
    end

    action :record_outcome, :atom do
      public?(false)
      argument(:item_id, :uuid, allow_nil?: false)
      argument(:token, :uuid, allow_nil?: false)

      argument(:outcome, :atom,
        allow_nil?: false,
        constraints: [one_of: [:succeeded, :failed, :skipped, :unknown]]
      )

      argument(:code, :string)

      run(fn input, _ ->
        args = input.arguments

        case AshBatchSpike.Store.finish(
               AshBatch.Config.repo(),
               args.item_id,
               args.token,
               args.outcome,
               args[:code]
             ) do
          {:ok, :ok} -> {:ok, :recorded}
          {:error, :stale_lease} -> {:ok, :stale}
        end
      end)
    end
  end

  policies do
    policy action_type(:read) do
      authorize_if(
        expr(exists(batch, owner_id == ^actor(:id) and tenant_id == ^actor(:tenant_id)))
      )
    end

    policy action(:record_outcome) do
      forbid_if(always())
    end
  end
end
