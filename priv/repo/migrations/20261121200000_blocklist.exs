defmodule Cantella.Repo.Migrations.Blocklist do
  use Ecto.Migration

  def change do
    # Results that failed or were turned down, never grabbed again unless
    # taken off (#123, #134). Matched by `key`: a torrent's info hash, or
    # the result's guid (a Soulseek folder's is "slsk://user/folder").
    create table(:blocklist, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :key, :text, null: false
      add :protocol, :text, null: false
      add :title, :text, null: false
      add :indexer, :text
      # A Soulseek user, left out of automatic grabs for a while.
      add :username, :text
      add :reason, :text, null: false
      add :download_id, references(:downloads, type: :binary_id, on_delete: :nilify_all)
      add :added_by_id, references(:users, type: :binary_id, on_delete: :nilify_all)
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:blocklist, [:protocol, :key])
    create index(:blocklist, [:username])

    alter table(:downloads) do
      # When it last got further, for telling a stalled download.
      add :progress_at, :utc_datetime_usec
      # Soulseek files asked for again after failing.
      add :retries, :integer, null: false, default: 0
    end
  end
end
