defmodule SongOrbit.Repo.Migrations.ReplaygainStatus do
  use Ecto.Migration

  def change do
    # How a set's tags compare with its measurement (#97, slice 2), kept
    # so Needs attention doesn't read every file's tags: "missing",
    # "outdated" or "current"; nil for Copies and sets not measured.
    alter table(:replaygain_sets) do
      add :status, :string
      add :status_at, :utc_datetime
    end

    create index(:replaygain_sets, [:status])
  end
end
