defmodule AshBatchSpike.Runner do
  @moduledoc """
  Durable dispatcher for host-allowlisted Ash actions. Oban and the batch ledger
  must use the same Ecto repo. Keep the storage-only submit/claim API out of the
  application's worker path.
  """
  alias AshBatchSpike.{Action, DispatchWorker, ExecutionStore, RecoveryWorker, Store}
  alias Ecto.Multi

  @doc "Submit a draft for a host-verified tenant and owner, atomically with its first job."
  def submit(oban, batch_id, tenant_id, owner_id) do
    with {:ok, id} <- Ecto.UUID.cast(batch_id),
         {:ok, repo} <- repo(oban) do
      Multi.new()
      |> Multi.run(:submitted, fn repo, _ ->
        with {:ok, %{tenant_id: ^tenant_id, owner_id: ^owner_id}} <-
               ExecutionStore.batch(repo, id),
             :ok <- Store.submit(repo, id) do
          {:ok, id}
        else
          {:error, :not_draft} = e -> e
          _ -> {:error, :not_found}
        end
      end)
      |> then(&Oban.insert(oban, &1, :dispatch, DispatchWorker.new(%{batch_id: id})))
      |> repo.transaction()
      |> case do
        {:ok, %{dispatch: job}} -> {:ok, job}
        {:error, stage, reason, _} -> {:error, {stage, reason}}
      end
    else
      :error -> {:error, :invalid_id}
      error -> error
    end
  end

  def dispatch(oban, batch_id) do
    with {:ok, repo} <- repo(oban),
         {:ok, batch} <- ExecutionStore.batch(repo, batch_id),
         {:ok, item} <- claim(repo, oban, batch_id) do
      if item do
        resolver = Application.get_env(:ash_batch_spike, :resolver, AshBatch.DeclarativeResolver)

        case Action.resolve(resolver, batch, item.key) do
          {:ok, target} -> start_action(repo, item, target)
          {:error, code} -> finish(repo, item, :failed, code)
        end
      end

      {:ok, :ok} = ExecutionStore.refresh_batch(repo, batch_id)
      :ok
    else
      {:error, :not_found} -> :ok
      error -> error
    end
  end

  defp claim(repo, oban, batch_id) do
    seconds = Application.get_env(:ash_batch_spike, :lease_seconds, 120)

    repo.transaction(fn ->
      case Store.claim(repo, batch_id, 1, seconds) do
        {:ok, []} ->
          nil

        {:ok, [item]} ->
          # Neither the watchdog nor the next drain job can outlive a rolled-back claim.
          enqueue!(
            repo,
            oban,
            RecoveryWorker.new(
              %{batch_id: batch_id, item_id: item.id, token: item.token},
              schedule_in: seconds
            )
          )

          enqueue!(repo, oban, DispatchWorker.new(%{batch_id: batch_id}))
          item

        {:error, reason} ->
          repo.rollback(reason)
      end
    end)
  end

  def recover(oban, batch_id, item_id, token) do
    with {:ok, repo} <- repo(oban),
         {:ok, state} <-
           repo.transaction(fn ->
             state = ExecutionStore.recover(repo, batch_id, item_id, token)

             if state == :requeued do
               enqueue!(repo, oban, DispatchWorker.new(%{batch_id: batch_id}))
             end

             state
           end) do
      if state == :not_due do
        {:snooze, 1}
      else
        {:ok, :ok} = ExecutionStore.refresh_batch(repo, batch_id)
        :ok
      end
    end
  end

  defp start_action(repo, item, %{mode: :transactional} = target) do
    if transactional_target?(repo, target.resource) do
      case ExecutionStore.authorize_execution(repo, item.id, item.token) do
        {:ok, :ok} -> execute_transactional(repo, item, target)
        {:error, :stale_lease} -> :ok
      end
    else
      finish(repo, item, :failed, "transactional_repo_mismatch")
    end
  end

  defp start_action(repo, item, target) do
    if Map.get(target, :mode, :conservative) == :conservative do
      case ExecutionStore.authorize_execution(repo, item.id, item.token) do
        {:ok, :ok} ->
          case Action.perform(target) do
            :succeeded -> finish(repo, item, :succeeded)
            {:failed, code} -> finish(repo, item, :failed, code)
            {:error, code} -> finish(repo, item, :unknown, code)
          end

        {:error, :stale_lease} ->
          :ok
      end
    else
      finish(repo, item, :failed, "unsupported_execution_mode")
    end
  end

  defp execute_transactional(repo, item, target) do
    result =
      repo.transaction(fn ->
        ExecutionStore.assert_started!(repo, item.id, item.token)

        case Action.perform(target) do
          :succeeded -> finish(repo, item, :succeeded)
          {kind, code} when kind in [:failed, :error] -> repo.rollback({:action_failed, code})
        end
      end)

    case result do
      {:ok, :ok} -> :ok
      {:error, :stale_lease} -> :ok
      {:error, {:action_failed, code}} -> finish(repo, item, :failed, code)
      {:error, _} -> finish(repo, item, :failed, "transaction_rolled_back")
    end
  end

  defp finish(repo, item, state, code \\ nil) do
    if repo != AshBatch.Config.repo(), do: raise("Oban repo must match the batch ledger")

    {:ok, result} =
      AshBatch.BatchItem
      |> Ash.ActionInput.for_action(:record_outcome, %{
        item_id: item.id,
        token: item.token,
        outcome: state,
        code: code
      })
      |> Ash.run_action(authorize?: false)

    if result in [:recorded, :stale], do: :ok
  end

  defp transactional_target?(repo, resource) do
    Ash.Resource.Info.data_layer(resource) == AshPostgres.DataLayer and
      AshPostgres.DataLayer.Info.repo(resource, :mutate) == repo and
      AshPostgres.DataLayer.Info.repo(resource, :read) == repo
  end

  defp enqueue!(repo, oban, changeset) do
    case Oban.insert(oban, changeset) do
      {:ok, job} -> job
      {:error, reason} -> repo.rollback(reason)
    end
  end

  defp repo(oban) do
    case Oban.config(oban) do
      %Oban.Config{repo: repo, get_dynamic_repo: nil, testing: testing}
      when testing in [:disabled, :manual] ->
        if repo.get_dynamic_repo() == repo,
          do: {:ok, repo},
          else: {:error, :dynamic_repo_unsupported}

      _ ->
        {:error, :fixed_postgres_oban_required}
    end
  end
end
