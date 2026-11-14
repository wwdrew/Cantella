defmodule SongOrbit.Repo.Migrations.AddDetailsToAudioFiles do
  use Ecto.Migration

  def change do
    alter table(:audio_files) do
      add :container, :string
      add :codec, :string
      add :bitrate, :integer
      add :sample_rate, :integer
      add :bit_depth, :integer
      add :channels, :integer
      add :duration_ms, :integer
      add :tag_format, :string
      add :tags, :map, null: false, default: %{}
      add :pictures, {:array, :map}, null: false, default: []
      add :inspected_at, :utc_datetime
      add :inspection_error, :text
    end

    create index(:audio_files, [:storage_root_id], where: "inspected_at IS NULL")
  end
end
