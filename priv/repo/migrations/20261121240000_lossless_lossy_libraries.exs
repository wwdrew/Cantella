defmodule Cantella.Repo.Migrations.LosslessLossyLibraries do
  use Ecto.Migration

  def change do
    # What a Storage Root holds (#132, decision 13): "lossless", "lossy",
    # or "any", as every root did before.
    alter table(:storage_roots) do
      add :holds, :text, null: false, default: "any"
    end

    # An Artist's own libraries, one for each kind, replacing the one.
    alter table(:artist_acquisition) do
      add :lossless_root_id, references(:storage_roots, type: :binary_id, on_delete: :nilify_all)
      add :lossy_root_id, references(:storage_roots, type: :binary_id, on_delete: :nilify_all)
    end

    execute(
      """
      UPDATE artist_acquisition
      SET lossless_root_id = import_storage_root_id, lossy_root_id = import_storage_root_id
      WHERE import_storage_root_id IS NOT NULL
      """,
      """
      UPDATE artist_acquisition SET import_storage_root_id = COALESCE(lossless_root_id, lossy_root_id)
      """
    )

    # The library's: the one import root becomes both defaults.
    execute(
      """
      INSERT INTO settings (key, value, inserted_at, updated_at)
      SELECT k, value, now(), now() FROM settings, unnest(ARRAY['import_lossless_root_id', 'import_lossy_root_id']) AS k
      WHERE key = 'import_storage_root_id'
      ON CONFLICT (key) DO NOTHING
      """,
      "DELETE FROM settings WHERE key IN ('import_lossless_root_id', 'import_lossy_root_id')"
    )

    alter table(:artist_acquisition) do
      remove :import_storage_root_id,
             references(:storage_roots, type: :binary_id, on_delete: :nilify_all)
    end
  end
end
