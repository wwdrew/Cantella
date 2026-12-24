defmodule Cantella.Repo.Migrations.CreateAcknowledgements do
  use Ecto.Migration

  def change do
    # A kind of problem on one album that an Editor has looked at and said is
    # fine as it is. Something new on the album still shows.
    create table(:acknowledgements) do
      add :release_id, references(:releases, type: :binary_id, on_delete: :delete_all),
        null: false

      add :kind, :string, null: false
      add :user_id, references(:users, on_delete: :nilify_all)

      timestamps(type: :utc_datetime)
    end

    create unique_index(:acknowledgements, [:release_id, :kind])
  end
end
