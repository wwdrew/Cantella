defmodule Cantella.Repo.Migrations.ReleaseNamingPattern do
  use Ecto.Migration

  def change do
    # A Release's own Naming Pattern, for names the library's pattern can't
    # give it, such as "(Custom Remaster)" on an Uncatalogued Release.
    alter table(:releases) do
      add :naming_pattern, :text
    end
  end
end
