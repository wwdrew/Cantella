defmodule SongOrbit.Repo.Migrations.KeptValues do
  use Ecto.Migration

  def change do
    # An Editor's "Keep mine" for a Suggested value that differs from the
    # Release's: not suggested again while both values stay as they were.
    create table(:kept_values, primary_key: false) do
      add :id, :binary_id, primary_key: true

      add :release_id, references(:releases, type: :binary_id, on_delete: :delete_all),
        null: false

      add :source, :string, null: false
      add :field, :string, null: false
      add :ours, :string
      add :theirs, :string
      add :user_id, references(:users, type: :binary_id, on_delete: :nilify_all)

      timestamps(type: :utc_datetime)
    end

    create unique_index(:kept_values, [:release_id, :source, :field])

    # The Discogs release ID the files carry under any name, so a source
    # doesn't suggest one that's there; their files are catalogued again.
    alter table(:releases) do
      add :discogs_release_id, :string
    end

    execute(
      "UPDATE audio_files SET catalogued_at = NULL WHERE track_id IS NOT NULL AND tags::text ILIKE '%discogs%'",
      ""
    )
  end
end
