defmodule SongOrbit.Repo.Migrations.AddFirstSeenAtToAudioFiles do
  use Ecto.Migration

  def change do
    # When the Scan that first found the file started, to the microsecond:
    # tells a move (appeared after the missing file was last seen) from a
    # copy (seen alongside it).
    alter table(:audio_files) do
      add :first_seen_at, :utc_datetime_usec, null: false, default: fragment("clock_timestamp()")
    end

    execute "UPDATE audio_files SET first_seen_at = inserted_at", ""
  end
end
