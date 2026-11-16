defmodule SongOrbit.Repo.Migrations.Fingerprints do
  use Ecto.Migration

  def change do
    # An audio payload's Chromaprint fingerprint, made once, and what
    # AcoustID said of it. Copies with the same audio share one.
    create table(:fingerprints, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :audio_hash, :binary, null: false
      add :duration, :integer
      add :fingerprint, :text
      # Why there's no fingerprint, when fpcalc couldn't make one.
      add :error, :string
      add :looked_up_at, :utc_datetime
      # "identified", "doubtful" (several recordings, or a low score) or "unknown".
      add :outcome, :string
      add :acoustid_id, :uuid
      add :recording_mbid, :uuid
      add :score, :float
      # The MusicBrainz releases AcoustID lists for the recording.
      add :releases, {:array, :map}, default: []

      timestamps(type: :utc_datetime)
    end

    create unique_index(:fingerprints, [:audio_hash])
    create index(:fingerprints, [:recording_mbid])
  end
end
