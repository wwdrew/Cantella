defmodule Cantella.Repo.Migrations.FingerprintsDoubtfulAlternatives do
  use Ecto.Migration

  def change do
    # Alternatives AcoustID offered when it wasn't sure, so an Editor can
    # choose; dismissed_at remembers "None of these".
    alter table(:fingerprints) do
      add :alternatives, {:array, :map}, null: false, default: []
      add :dismissed_at, :utc_datetime
    end

    create index(:fingerprints, [:outcome, :dismissed_at])
  end
end
