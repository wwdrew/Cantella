defmodule Cantella.Repo.Migrations.AddIntegrityToAudioFiles do
  use Ecto.Migration

  def change do
    alter table(:audio_files) do
      add :integrity_checked_at, :utc_datetime
      add :integrity_problem, :text
    end

    create index(:audio_files, [:integrity_checked_at])
  end
end
