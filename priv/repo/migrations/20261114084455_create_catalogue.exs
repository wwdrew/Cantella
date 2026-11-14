defmodule SongOrbit.Repo.Migrations.CreateCatalogue do
  use Ecto.Migration

  def change do
    create table(:artists, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :name, :text, null: false
      add :sort_name, :text
      # Lower-cased, trimmed name: how artists without a MusicBrainz ID match.
      add :name_key, :text, null: false
      add :musicbrainz_id, :uuid
      timestamps(type: :utc_datetime)
    end

    create unique_index(:artists, [:musicbrainz_id])
    create unique_index(:artists, [:name_key], where: "musicbrainz_id IS NULL")

    create table(:releases, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :title, :text, null: false
      add :artist_id, references(:artists, type: :binary_id, on_delete: :nilify_all)
      add :date, :text
      add :year, :integer
      add :compilation, :boolean, null: false, default: false
      add :musicbrainz_id, :uuid
      # How files are grouped into this Release; see Catalogue.
      add :grouping_key, :text, null: false
      timestamps(type: :utc_datetime)
    end

    create unique_index(:releases, [:grouping_key])
    create index(:releases, [:artist_id])

    create table(:recordings, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :title, :text
      add :artist_id, references(:artists, type: :binary_id, on_delete: :nilify_all)
      add :length_ms, :integer
      add :musicbrainz_id, :uuid
      timestamps(type: :utc_datetime)
    end

    create unique_index(:recordings, [:musicbrainz_id])

    create table(:tracks, primary_key: false) do
      add :id, :binary_id, primary_key: true

      add :release_id, references(:releases, type: :binary_id, on_delete: :delete_all),
        null: false

      add :recording_id, references(:recordings, type: :binary_id), null: false
      add :artist_id, references(:artists, type: :binary_id, on_delete: :nilify_all)
      add :title, :text, null: false
      add :disc_number, :integer, null: false, default: 1
      add :track_number, :integer
      # Disc and track number, or disc and title when there's no number.
      add :position_key, :text, null: false
      timestamps(type: :utc_datetime)
    end

    create unique_index(:tracks, [:release_id, :position_key])
    create index(:tracks, [:recording_id])

    alter table(:audio_files) do
      add :track_id, references(:tracks, type: :binary_id, on_delete: :nilify_all)
      add :recording_id, references(:recordings, type: :binary_id, on_delete: :nilify_all)
      add :catalogued_at, :utc_datetime
    end

    create index(:audio_files, [:track_id])
    create index(:audio_files, [:recording_id])

    create table(:metadata_field_provenances, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :subject_type, :string, null: false
      add :subject_id, :binary_id, null: false
      add :field, :string, null: false
      add :source, :string, null: false
      add :audio_file_id, references(:audio_files, type: :binary_id, on_delete: :nilify_all)
      add :value, :text
      add :previous_value, :text
      add :protected, :boolean, null: false, default: false
      timestamps(type: :utc_datetime)
    end

    create unique_index(:metadata_field_provenances, [:subject_type, :subject_id, :field])
  end
end
