defmodule Cantella.Repo.Migrations.AddLastUsedToUsersTokens do
  use Ecto.Migration

  def change do
    alter table(:users_tokens) do
      add :last_used_at, :utc_datetime
    end
  end
end
