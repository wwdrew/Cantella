defmodule SongOrbit.Repo.Migrations.RipLookups do
  use Ecto.Migration

  def change do
    # What AccurateRip and CTDB said of a disc (#22, slice 4), by its
    # table of contents as CTDB writes it, so every Release of the same
    # pressing shares one answer.
    create table(:rip_lookups, primary_key: false) do
      add :toc, :text, primary_key: true
      # %{"status" => "found" | "not_found" | "unavailable" | "off", ...}
      add :accuraterip, :map, null: false, default: %{}
      add :ctdb, :map, null: false, default: %{}
      add :fetched_at, :utc_datetime, null: false

      timestamps(type: :utc_datetime)
    end
  end
end
