defmodule Cantella.Repo.Migrations.CreateReleaseDiscs do
  use Ecto.Migration

  def change do
    # What an Editor has confirmed about one disc of a Release: its own
    # catalogue number and its name. Anything not confirmed is read from the
    # files' tags or suggested from MusicBrainz, and never stored here.
    create table(:release_discs, primary_key: false) do
      add :id, :binary_id, primary_key: true

      add :release_id, references(:releases, type: :binary_id, on_delete: :delete_all),
        null: false

      add :number, :integer, null: false
      add :catalog_number, :string
      add :title, :string
      add :user_id, references(:users, on_delete: :nilify_all)

      timestamps(type: :utc_datetime)
    end

    create unique_index(:release_discs, [:release_id, :number])
  end
end
