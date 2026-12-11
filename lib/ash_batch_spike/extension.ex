defmodule AshBatch.Extension.Entry do
  @moduledoc false
  defstruct [:name, :mode, :snapshot, :identities, :__spark_metadata__]
end

defmodule AshBatch.Extension.Verify do
  @moduledoc false
  use Spark.Dsl.Verifier

  @impl true
  def verify(dsl) do
    entries = Spark.Dsl.Verifier.get_entities(dsl, [:ash_batch])
    names = Enum.map(entries, & &1.name)
    attrs = Ash.Resource.Info.attributes(dsl)
    identities = Ash.Resource.Info.identities(dsl)

    bad =
      Enum.find_value(entries, fn entry ->
        action = Ash.Resource.Info.action(dsl, entry.name)

        cond do
          !action || action.type not in [:update, :destroy] ->
            "action #{inspect(entry.name)} must be an existing update or destroy action"

          !Enum.any?(attrs, & &1.primary_key?) ->
            "a primary key is required"

          Enum.any?(entry.identities, fn name ->
            not Enum.any?(identities, fn identity ->
              identity.name == name and is_nil(identity.where) and identity.keys != [] and
                  Enum.all?(identity.keys, fn key -> Enum.any?(attrs, &(&1.name == key)) end)
            end)
          end) ->
            "named lookup identities must be unconditional and use attributes only"

          Enum.any?(entry.snapshot, fn name ->
            !Enum.any?(attrs, &(&1.name == name && &1.public? && !&1.sensitive?))
          end) ->
            "snapshot fields must be public, non-sensitive attributes"

          true ->
            nil
        end
      end)

    reason = if Enum.uniq(names) != names, do: "duplicate batch action", else: bad

    if reason do
      {:error,
       Spark.Error.DslError.exception(
         module: Spark.Dsl.Verifier.get_persisted(dsl, :module),
         path: [:ash_batch],
         message: reason
       )}
    else
      :ok
    end
  end
end

defmodule AshBatch.Extension do
  @moduledoc "Opt existing Ash update and destroy actions into batching."
  alias Spark.Dsl.{Entity, Section}

  @action %Entity{
    name: :action,
    target: AshBatch.Extension.Entry,
    args: [:name],
    schema: [
      name: [type: :atom, required: true],
      mode: [type: {:in, [:conservative, :transactional]}, default: :conservative],
      snapshot: [type: {:list, :atom}, default: []],
      identities: [type: {:list, :atom}, default: []]
    ]
  }

  use Spark.Dsl.Extension,
    sections: [%Section{name: :ash_batch, entities: [@action]}],
    verifiers: [AshBatch.Extension.Verify]

  def entries(resource), do: Spark.Dsl.Extension.get_entities(resource, [:ash_batch])
end
