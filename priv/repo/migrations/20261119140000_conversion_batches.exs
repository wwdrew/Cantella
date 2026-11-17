defmodule SongOrbit.Repo.Migrations.ConversionBatches do
  use Ecto.Migration

  def change do
    # Conversions approved together, such as every Release of an Artist (#37).
    alter table(:conversions) do
      add :batch_id, :binary_id
    end

    create index(:conversions, [:batch_id])
  end
end
