defmodule AshBatchSpike.Repo.Migrations.AddExecutionFence do
  use Ecto.Migration

  def up do
    alter table(:ash_batch_item_attempts) do
      add(:execution_started_at, :utc_datetime_usec)
    end

    # A lease created by the storage-only API may already have run outside the library.
    # Treat every pre-existing attempt as potentially executed, not safe to requeue.
    execute("UPDATE ash_batch_item_attempts SET execution_started_at = started_at")
  end

  def down do
    alter table(:ash_batch_item_attempts) do
      remove(:execution_started_at)
    end
  end
end
