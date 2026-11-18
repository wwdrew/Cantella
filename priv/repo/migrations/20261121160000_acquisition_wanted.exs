defmodule Cantella.Repo.Migrations.AcquisitionWanted do
  use Ecto.Migration

  def change do
    # Download Rules (#121, decision 6), as Lidarr's profiles.
    create table(:quality_profiles, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :name, :text, null: false
      # Acceptable qualities, best first, and the one where Cantella stops
      # looking for better.
      add :qualities, {:array, :text}, null: false, default: []
      add :cutoff, :text, null: false
      timestamps(type: :utc_datetime_usec)
    end

    create table(:release_profiles, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :name, :text, null: false
      # A result must have one of `required` (when there are any) and
      # none of `ignored`; each of `preferred` it has adds its score.
      add :required, {:array, :text}, null: false, default: []
      add :ignored, {:array, :text}, null: false, default: []
      add :preferred, {:array, :map}, null: false, default: []
      timestamps(type: :utc_datetime_usec)
    end

    create table(:metadata_profiles, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :name, :text, null: false
      # Which kinds of Discography entry count.
      add :kinds, {:array, :text}, null: false, default: []
      timestamps(type: :utc_datetime_usec)
    end

    # An Artist's own acquisition settings: what of theirs is Wanted, and
    # the profiles and Import Storage Root that override the library's.
    create table(:artist_acquisition, primary_key: false) do
      add :artist_id, references(:artists, type: :binary_id, on_delete: :delete_all),
        primary_key: true

      add :wanted_mode, :text, null: false, default: "none"
      add :wanted_mode_at, :utc_datetime_usec
      add :set_by_id, references(:users, type: :binary_id, on_delete: :nilify_all)

      add :quality_profile_id,
          references(:quality_profiles, type: :binary_id, on_delete: :nilify_all)

      add :release_profile_id,
          references(:release_profiles, type: :binary_id, on_delete: :nilify_all)

      add :metadata_profile_id,
          references(:metadata_profiles, type: :binary_id, on_delete: :nilify_all)

      add :import_storage_root_id,
          references(:storage_roots, type: :binary_id, on_delete: :nilify_all)

      timestamps(type: :utc_datetime_usec)
    end

    # What Cantella should download (#121, decision 5): a Discography
    # entry, or one edition of it.
    create table(:wanted, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :artist_id, references(:artists, type: :binary_id, on_delete: :delete_all), null: false
      add :source, :text, null: false
      add :item_type, :text, null: false
      add :item_id, :text, null: false
      add :title, :text, null: false
      add :year, :integer
      add :edition_type, :text
      add :edition_id, :text
      add :edition_title, :text
      add :added_by_id, references(:users, type: :binary_id, on_delete: :nilify_all)
      add :searched_at, :utc_datetime_usec
      add :last_result, :text
      add :fulfilled_at, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:wanted, [:artist_id, :item_type, :item_id, :edition_id],
             nulls_distinct: false
           )

    alter table(:downloads) do
      add :wanted_id, references(:wanted, type: :binary_id, on_delete: :nilify_all)
      # Whether Cantella grabbed it by itself, for a Wanted entry.
      add :automatic, :boolean, null: false, default: false
    end

    # Lidarr's defaults, adapted to a library of logged CD rips.
    execute(
      """
      INSERT INTO quality_profiles (id, name, qualities, cutoff, inserted_at, updated_at)
      VALUES (gen_random_uuid(), 'Lossless', ARRAY['flac_24', 'flac', 'alac'], 'flac', now(), now())
      """,
      "DELETE FROM quality_profiles WHERE name = 'Lossless'"
    )

    execute(
      """
      INSERT INTO release_profiles (id, name, required, ignored, preferred, inserted_at, updated_at)
      VALUES (gen_random_uuid(), 'Logs and cues', '{}', '{}',
        ARRAY['{"term": "log", "score": 10}'::jsonb, '{"term": "cue", "score": 5}'::jsonb],
        now(), now())
      """,
      "DELETE FROM release_profiles WHERE name = 'Logs and cues'"
    )

    execute(
      """
      INSERT INTO metadata_profiles (id, name, kinds, inserted_at, updated_at)
      VALUES (gen_random_uuid(), 'Albums and EPs', ARRAY['album', 'ep'], now(), now())
      """,
      "DELETE FROM metadata_profiles WHERE name = 'Albums and EPs'"
    )
  end
end
