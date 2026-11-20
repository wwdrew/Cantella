defmodule Cantella.Repo.Migrations.ReleaseGroups do
  use Ecto.Migration

  def change do
    create table(:release_groups, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :title, :string, null: false
      add :artist_id, references(:artists, type: :binary_id, on_delete: :nilify_all)
      add :year, :integer
      # Discography listing: kind/thumb/official from the sources; listed when
      # currently in a source Discography; first_seen_at when first listed.
      add :kind, :string
      add :thumb, :text
      add :official, :boolean
      add :listed, :boolean, null: false, default: false
      add :first_seen_at, :utc_datetime_usec

      timestamps(type: :utc_datetime)
    end

    alter table(:releases) do
      add :release_group_id,
          references(:release_groups, type: :binary_id, on_delete: :nilify_all)

      # Edition details, from the files' standard tags.
      add :label, :string
      add :catalog_number, :string
      add :barcode, :string
      add :media, :string
      add :country, :string

      # Grouping evidence from the tags.
      add :release_group_mbid, :uuid
      add :discogs_master_id, :string
    end

    create index(:releases, [:release_group_id])
    create index(:release_groups, [:artist_id, :listed])

    # An Editor's "Same album as…" or "Not the same album" for two Releases,
    # held once per pair with the lower id first.
    create table(:release_group_choices, primary_key: false) do
      add :id, :binary_id, primary_key: true

      add :release_id, references(:releases, type: :binary_id, on_delete: :delete_all),
        null: false

      add :other_release_id, references(:releases, type: :binary_id, on_delete: :delete_all),
        null: false

      add :same, :boolean, null: false
      add :user_id, references(:users, type: :binary_id, on_delete: :nilify_all)
      # Set when an Editor keeps the choice although the tags disagree.
      add :kept_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create unique_index(:release_group_choices, [:release_id, :other_release_id])

    # Every existing Release starts as its own Release Group, and its files
    # are catalogued again so their Edition details and IDs are read.
    execute(
      """
      INSERT INTO release_groups (id, title, artist_id, year, listed, inserted_at, updated_at)
      SELECT id, title, artist_id, year, false, now(), now() FROM releases
      """,
      ""
    )

    execute("UPDATE releases SET release_group_id = id", "")
    execute("UPDATE audio_files SET catalogued_at = NULL WHERE track_id IS NOT NULL", "")
  end
end
