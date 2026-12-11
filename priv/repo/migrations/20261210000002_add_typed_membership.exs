defmodule AshBatchSpike.Repo.Migrations.AddTypedMembership do
  use Ecto.Migration

  def change do
    alter table(:ash_batches) do
      add(:action_input, :map, null: false, default: %{})
    end

    alter table(:ash_batch_items) do
      add(:snapshot, :map)
    end

    create(index(:ash_batch_items, [:batch_id, :inserted_at, :id]))
  end
end
