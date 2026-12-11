defmodule AshBatchSpike.Application do
  @moduledoc false
  use Application

  @impl true
  def start(_type, _args) do
    # Oban resolves persisted worker names without creating atoms. On a cold
    # boot no dispatch code may have run yet to load these modules.
    Code.ensure_loaded!(AshBatchSpike.DispatchWorker)
    Code.ensure_loaded!(AshBatchSpike.RecoveryWorker)
    Supervisor.start_link([], strategy: :one_for_one, name: AshBatchSpike.Supervisor)
  end
end
