defmodule Cantella.Repo.Migrations.Soulseek do
  use Ecto.Migration

  def change do
    # Soulseek has no feed, so Wanted entries are searched on it again
    # with back-off (#131, decision 5).
    alter table(:wanted) do
      add :soulseek_searched_at, :utc_datetime_usec
    end
  end
end
