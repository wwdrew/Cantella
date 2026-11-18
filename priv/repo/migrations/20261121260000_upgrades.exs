defmodule Cantella.Repo.Migrations.Upgrades do
  use Ecto.Migration

  def change do
    # A Wanted entry held below its cutoff (#124): the Release it's held
    # as, and its best quality there.
    alter table(:wanted) do
      add :release_id, references(:releases, type: :binary_id, on_delete: :nilify_all)
      add :held_quality, :text
    end

    # An upgrade imported alongside what was held, shown in Needs
    # attention until it's dealt with.
    alter table(:downloads) do
      add :upgrade_from, :text
      add :upgrade_release_id, references(:releases, type: :binary_id, on_delete: :nilify_all)
      add :notice_dismissed_at, :utc_datetime_usec
    end

    # Moved to the Recycle Bin: gone from the library, not missing.
    alter table(:audio_files) do
      add :recycled_at, :utc_datetime_usec
    end

    # Files moved to the Recycle Bin together (#132, #124): never deleted
    # but by Empty.
    create table(:recycle_batches, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :title, :text, null: false
      add :release_id, references(:releases, type: :binary_id, on_delete: :nilify_all)
      add :download_id, references(:downloads, type: :binary_id, on_delete: :nilify_all)
      # Each file: audio_file_id, from (where it was), to (where it is), size.
      add :entries, {:array, :map}, null: false, default: []
      add :size, :bigint, null: false, default: 0
      add :recycled_by_id, references(:users, type: :binary_id, on_delete: :nilify_all)
      add :dismissed_at, :utc_datetime_usec
      add :emptied_at, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec)
    end
  end
end
