defmodule AshBatchSpike.RecoveryWorker do
  use Oban.Worker, queue: :ash_batch_recovery, max_attempts: 20

  @impl true
  def perform(%Oban.Job{
        args: %{"batch_id" => batch_id, "item_id" => item_id, "token" => token},
        conf: conf
      }) do
    AshBatchSpike.Runner.recover(conf.name, batch_id, item_id, token)
  end
end
