defmodule Cantella.Repo.Migrations.UnreadRipLogs do
  use Ecto.Migration

  def change do
    alter table(:rip_checks) do
      add :unread, {:array, :string}, null: false, default: []
    end
  end
end
