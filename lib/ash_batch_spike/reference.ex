defmodule AshBatch.Reference do
  @moduledoc """
  Explicit reference to an existing record. Maps contain exactly the primary
  key fields; use `identity/2` for an explicitly allowed named identity.
  """
  @enforce_keys [:identity, :fields]
  defstruct [:identity, :fields]

  def identity(name, fields) when is_atom(name) and is_map(fields),
    do: %__MODULE__{identity: name, fields: fields}

  def primary_key(resource, fields),
    do: typed_fields(resource, Ash.Resource.Info.primary_key(resource), fields)

  def resolve(resource, entry, reference, mode, ash_opts) do
    primary = Ash.Resource.Info.primary_key(resource)

    with {:ok, fields, values} <- selected(resource, entry, reference, primary),
         {:ok, key, snapshot} <- locate(resource, entry, fields, values, primary, mode, ash_opts) do
      {:ok, %{key: key, snapshot: snapshot}}
    end
  end

  defp selected(resource, entry, %__MODULE__{identity: name, fields: values}, _primary) do
    with true <- name in entry.identities,
         %{keys: fields, where: nil} <-
           Enum.find(Ash.Resource.Info.identities(resource), &(&1.name == name)),
         {:ok, fields_values} <- typed_fields(resource, fields, values) do
      {:ok, fields, fields_values}
    else
      _ -> {:error, :invalid_reference}
    end
  end

  defp selected(resource, _entry, %{__struct__: resource} = record, primary) do
    selected(resource, nil, Map.take(record, primary), primary)
  end

  defp selected(_resource, _entry, %{__struct__: _}, _primary), do: {:error, :invalid_reference}

  defp selected(resource, _entry, values, primary) do
    with {:ok, fields_values} <- typed_fields(resource, primary, values) do
      {:ok, primary, fields_values}
    end
  end

  defp locate(resource, _entry, fields, values, fields, :remove, _opts) do
    with {:ok, key} <- encode_key(resource, values), do: {:ok, key, nil}
  end

  defp locate(resource, entry, _fields, values, primary, mode, opts) do
    query = resource |> Ash.Query.new() |> Ash.Query.do_filter(Map.to_list(values))

    with {:ok, %{__struct__: ^resource} = loaded} <- Ash.read_one(query, opts),
         {:ok, key} <- encode_key(resource, Map.take(loaded, primary)),
         {:ok, snapshot} <-
           snapshot(resource, loaded, if(mode == :add, do: entry.snapshot, else: [])) do
      {:ok, key, snapshot}
    else
      {:error, :unsupported_key} = error -> error
      {:error, :invalid_snapshot} = error -> error
      _ -> {:error, :record_unavailable}
    end
  end

  defp typed_fields(resource, fields, values) when is_map(values) and fields != [] do
    keys = Map.keys(values)
    names = Enum.map(fields, &Atom.to_string/1)

    if length(keys) == length(fields) and
         Enum.all?(keys, fn key ->
           (is_atom(key) and key in fields) or (is_binary(key) and key in names)
         end) do
      Enum.reduce_while(fields, {:ok, %{}}, fn field, {:ok, acc} ->
        attr = Ash.Resource.Info.attribute(resource, field)
        raw = Map.get(values, field, Map.get(values, Atom.to_string(field)))

        with %{type: type, constraints: constraints} <- attr,
             {:ok, cast} when not is_nil(cast) <- Ash.Type.cast_input(type, raw, constraints),
             {:ok, constrained} when not is_nil(constrained) <-
               Ash.Type.apply_constraints(type, cast, constraints) do
          {:cont, {:ok, Map.put(acc, field, constrained)}}
        else
          _ -> {:halt, {:error, :invalid_reference}}
        end
      end)
    else
      {:error, :invalid_reference}
    end
  end

  defp typed_fields(_, _, _), do: {:error, :invalid_reference}

  # JSON scalars are an intentional spike boundary. Never persist serialized
  # BEAM terms. Verify round-trip through the declared Ash type before enqueue.
  defp encode_key(resource, fields) do
    Enum.reduce_while(fields, {:ok, %{}}, fn {field, value}, {:ok, acc} ->
      %{type: type, constraints: constraints} = Ash.Resource.Info.attribute(resource, field)

      with {:ok, data} when is_binary(data) or is_integer(data) or is_boolean(data) <-
             Ash.Type.dump_to_embedded(type, value, constraints),
           true <- not is_binary(data) or (byte_size(data) <= 1024 and String.valid?(data)),
           {:ok, ^value} <- Ash.Type.cast_input(type, data, constraints) do
        {:cont, {:ok, Map.put(acc, Atom.to_string(field), data)}}
      else
        _ -> {:halt, {:error, :unsupported_key}}
      end
    end)
  end

  defp snapshot(_, _, []), do: {:ok, nil}

  defp snapshot(resource, record, allowlist) do
    result =
      Enum.reduce(allowlist, %{}, fn field, acc ->
        attr = Ash.Resource.Info.attribute(resource, field)

        with %{public?: true, sensitive?: false, type: type, constraints: constraints} <- attr,
             value
             when not is_struct(value, Ash.ForbiddenField) and not is_struct(value, Ash.NotLoaded) <-
               Map.fetch!(record, field),
             {:ok, data}
             when is_binary(data) or is_number(data) or is_boolean(data) or is_nil(data) <-
               Ash.Type.dump_to_embedded(type, value, constraints) do
          Map.put(acc, Atom.to_string(field), data)
        else
          _ -> acc
        end
      end)

    case Jason.encode(result) do
      {:ok, json} when byte_size(json) <= 4096 -> {:ok, result}
      _ -> {:error, :invalid_snapshot}
    end
  end
end
