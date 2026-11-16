defmodule SongOrbit.Repo.Migrations.UncataloguedReleases do
  use Ecto.Migration

  def change do
    # An Uncatalogued Release (#48): its kind, where it came from, who said so.
    # SongOrbit's own record, never written to files.
    alter table(:releases) do
      add :uncatalogued_kind, :string
      add :uncatalogued_note, :text
      add :uncatalogued_by_id, references(:users, on_delete: :nilify_all)
      add :uncatalogued_at, :utc_datetime
      # The hint that it looks uncatalogued was dismissed.
      add :uncatalogued_hint_dismissed, :boolean, default: false, null: false
    end
  end
end
