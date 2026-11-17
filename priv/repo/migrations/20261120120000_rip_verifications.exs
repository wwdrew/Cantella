defmodule SongOrbit.Repo.Migrations.RipVerifications do
  use Ecto.Migration

  def change do
    alter table(:rip_logs) do
      # How many audio tracks the disc has, as placed: AccurateRip leaves
      # out the first and last tracks' outer five sectors.
      add :audio_tracks, :integer
      # Whether the ripper's CRC counted silent samples (EAC can leave
      # them out, which no other CRC here does).
      add :crc_counts_silence, :boolean, null: false, default: true
    end

    # Each Audio File a placed log describes, checked against it (#22,
    # slice 2): its checksums now, what each log says, and the verdict.
    create table(:rip_verifications, primary_key: false) do
      add :audio_file_id, references(:audio_files, type: :binary_id, on_delete: :delete_all),
        primary_key: true

      add :release_id, references(:releases, type: :binary_id, on_delete: :delete_all)
      add :verdict, :string, null: false
      add :rip_log_id, references(:rip_logs, type: :binary_id, on_delete: :nilify_all)
      add :audio_hash, :binary
      add :computed, :map, null: false, default: %{}
      add :comparisons, {:array, :map}, null: false, default: []
      add :reason, :string
      add :checked_at, :utc_datetime, null: false

      timestamps(type: :utc_datetime)
    end

    create index(:rip_verifications, [:release_id])
    create index(:rip_verifications, [:verdict])
  end
end
