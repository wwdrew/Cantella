defmodule Cantella.Repo.Migrations.DropFieldProvenances do
  use Ecto.Migration

  # Provenance now comes from Tag History (#150); this only ever said "imported".
  def up do
    drop table(:metadata_field_provenances)
  end

  def down do
    create table(:metadata_field_provenances, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :subject_type, :string, null: false
      add :subject_id, :binary_id, null: false
      add :field, :string, null: false
      add :source, :string, null: false
      add :audio_file_id, references(:audio_files, type: :binary_id, on_delete: :nilify_all)
      add :value, :text
      add :previous_value, :text
      add :protected, :boolean, null: false, default: false

      timestamps(type: :utc_datetime)
    end

    create unique_index(:metadata_field_provenances, [:subject_type, :subject_id, :field])
  end
end
