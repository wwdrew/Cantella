defmodule SongOrbit.Repo.Migrations.Replaygain do
  use Ecto.Migration

  def change do
    # One Release's files of one kind in one Storage Root (its FLACs, or
    # its AAC Copies on the phone), measured together (#97): each file's
    # loudness and true peak, and the album's over all of them.
    create table(:replaygain_sets, primary_key: false) do
      add :id, :binary_id, primary_key: true

      add :release_id, references(:releases, type: :binary_id, on_delete: :delete_all),
        null: false

      add :storage_root_id, references(:storage_roots, type: :binary_id, on_delete: :delete_all),
        null: false

      # "flac", "m4a/aac" and so on.
      add :kind, :text, null: false
      # A hash of the set's files and their audio, to notice a change.
      add :audio_key, :text, null: false
      # By Audio File ID: %{"lufs" => -5.926, "peak" => 1.027}.
      add :files, :map, null: false, default: %{}
      add :album_lufs, :float
      add :album_peak, :float
      # How many of the Release's Tracks the set has, and of how many.
      add :tracks, :integer, null: false, default: 0
      add :release_tracks, :integer, null: false, default: 0
      add :error, :text
      add :measured_at, :utc_datetime, null: false

      timestamps(type: :utc_datetime)
    end

    create unique_index(:replaygain_sets, [:release_id, :storage_root_id, :kind])
  end
end
