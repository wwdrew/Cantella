defmodule Cantella.Repo.Migrations.AddAcceptedMissingToReleases do
  use Ecto.Migration

  def change do
    alter table(:releases) do
      add :accepted_missing, {:array, :string}, null: false, default: []
    end
  end
end
