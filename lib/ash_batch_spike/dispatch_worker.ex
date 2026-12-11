defmodule AshBatchSpike.DispatchWorker do
  use Oban.Worker, queue: :ash_batch, max_attempts: 20

  @impl true
  def perform(%Oban.Job{args: %{"batch_id" => batch_id}, conf: conf}) do
    AshBatchSpike.Runner.dispatch(conf.name, batch_id)
  end

  @impl true
  def timeout(_job), do: :timer.minutes(1)
end
