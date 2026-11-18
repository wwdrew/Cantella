defmodule Cantella.Repo.Migrations.JobFailuresSeen do
  use Ecto.Migration

  def change do
    alter table(:users) do
      # Jobs that failed before this aren't counted in the Activity drawer.
      add :job_failures_seen_at, :utc_datetime_usec
    end
  end
end
