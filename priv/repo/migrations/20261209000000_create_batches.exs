defmodule AshBatchSpike.Repo.Migrations.CreateBatches do
  use Ecto.Migration

  def change do
    create table(:ash_batches, primary_key: false) do
      add(:id, :uuid, primary_key: true)
      add(:tenant_id, :string, null: false)
      add(:owner_id, :string, null: false)
      add(:resource, :string, null: false)
      add(:action, :string, null: false)
      add(:state, :string, null: false, default: "draft")
      add(:submitted_at, :utc_datetime_usec)
      add(:finished_at, :utc_datetime_usec)
      timestamps(type: :utc_datetime_usec)
    end

    create(
      constraint(:ash_batches, :ash_batches_state_check,
        check:
          "state IN ('draft','running','paused','completed','completed_with_errors','cancelled')"
      )
    )

    create table(:ash_batch_items, primary_key: false) do
      add(:id, :uuid, primary_key: true)
      add(:batch_id, references(:ash_batches, type: :uuid, on_delete: :delete_all), null: false)
      add(:resource_key, :map, null: false)
      add(:resource_key_hash, :binary, null: false)
      add(:state, :string, null: false, default: "pending")
      add(:attempt_count, :integer, null: false, default: 0)
      add(:lease_token, :uuid)
      add(:lease_expires_at, :utc_datetime_usec)
      add(:started_at, :utc_datetime_usec)
      add(:finished_at, :utc_datetime_usec)
      add(:last_error_code, :string)
      add(:last_error_details, :map)
      timestamps(type: :utc_datetime_usec)
    end

    create(unique_index(:ash_batch_items, [:batch_id, :resource_key_hash]))
    create(index(:ash_batch_items, [:batch_id, :state]))
    create(index(:ash_batch_items, [:state, :lease_expires_at]))

    create(
      constraint(:ash_batch_items, :ash_batch_items_state_check,
        check: "state IN ('pending','leased','succeeded','failed','skipped','blocked','unknown')"
      )
    )

    create table(:ash_batch_item_attempts, primary_key: false) do
      add(:id, :uuid, primary_key: true)

      add(:item_id, references(:ash_batch_items, type: :uuid, on_delete: :delete_all),
        null: false
      )

      add(:attempt_number, :integer, null: false)
      add(:lease_token, :uuid, null: false)
      add(:state, :string, null: false, default: "started")
      add(:error_code, :string)
      add(:started_at, :utc_datetime_usec, null: false)
      add(:finished_at, :utc_datetime_usec)
    end

    create(unique_index(:ash_batch_item_attempts, [:item_id, :attempt_number]))
  end
end
