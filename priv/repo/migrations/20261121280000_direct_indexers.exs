defmodule Cantella.Repo.Migrations.DirectIndexers do
  use Ecto.Migration

  # Torznab and Newznab indexers added directly, without Prowlarr (#125).
  def change do
    alter table(:acquisition_indexers) do
      modify :prowlarr_id, :integer, null: true, from: {:integer, null: false}
      # "prowlarr", "torznab" or "newznab".
      add :kind, :text, null: false, default: "prowlarr"
      add :url, :text
      add :api_path, :text
      add :api_key, :text
    end
  end
end
