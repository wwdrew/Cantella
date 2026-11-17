defmodule SongOrbit.Repo.Migrations.ReplaygainCopies do
  use Ecto.Migration

  def change do
    # A Copy made since #97 gets ReplayGain measured on its own audio as
    # part of its Conversion; ones made before show under Update Copies.
    alter table(:conversion_files) do
      add :replaygain_pending, :boolean, null: false, default: false
    end

    # Whether a set is made of Copies, which Update Copies looks after.
    alter table(:replaygain_sets) do
      add :copies, :boolean, null: false, default: false
    end
  end
end
