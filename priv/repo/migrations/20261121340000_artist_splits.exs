defmodule Cantella.Repo.Migrations.ArtistSplits do
  use Ecto.Migration

  def change do
    # What's been decided about an Artist whose name looks like a
    # collaboration (#177): split into its artists, kept whole, or left
    # unsure for you, with the parts that were found.
    create table(:artist_splits, primary_key: false) do
      add :artist_id, references(:artists, type: :binary_id, on_delete: :delete_all),
        primary_key: true

      add :status, :string, null: false
      add :source, :string, null: false
      add :parts, {:array, :string}, null: false, default: []
      add :user_id, references(:users, type: :binary_id, on_delete: :nilify_all)

      timestamps(type: :utc_datetime_usec)
    end

    # The artists a split credit is made of, in order.
    create table(:artist_split_members, primary_key: false) do
      add :split_id,
          references(:artist_splits,
            column: :artist_id,
            type: :binary_id,
            on_delete: :delete_all
          ),
          null: false

      add :member_id, references(:artists, type: :binary_id, on_delete: :delete_all), null: false
      add :position, :integer, null: false
    end

    create unique_index(:artist_split_members, [:split_id, :member_id])
    create index(:artist_split_members, [:member_id])
  end
end
