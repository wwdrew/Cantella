defmodule SongOrbit.Repo.Migrations.RipLogs do
  use Ecto.Migration

  def change do
    # Each rip log session found in a Release's folders (#22), as read,
    # and the disc of the Release it was placed on by its contents.
    create table(:rip_logs, primary_key: false) do
      add :id, :binary_id, primary_key: true

      add :release_id, references(:releases, type: :binary_id, on_delete: :delete_all),
        null: false

      add :path, :text, null: false
      # Sessions of one file (EAC appends re-rips), from 0.
      add :session, :integer, null: false, default: 0
      add :ripper, :string, null: false
      add :version, :string
      add :language, :string
      add :signature, :string, null: false
      add :ripped_at, :string
      add :drive, :string
      add :read_offset, :integer
      add :secure, :boolean
      add :gap_handling, :string
      add :range, :boolean, null: false, default: false
      add :toc, {:array, :map}, null: false, default: []
      # Per track as read, with the Audio Files it was placed on.
      add :tracks, {:array, :map}, null: false, default: []
      add :image, :map
      add :disc_number, :integer
      # Why it wasn't placed, when it wasn't.
      add :unplaced, :string
      add :problems, {:array, :string}, null: false, default: []

      timestamps(type: :utc_datetime)
    end

    create index(:rip_logs, [:release_id])

    # When each Release's logs were last read, and what they were read
    # from, so they're read again only when that changes.
    create table(:rip_checks, primary_key: false) do
      add :release_id, references(:releases, type: :binary_id, on_delete: :delete_all),
        primary_key: true

      add :listing, :text
      add :stale, :boolean, null: false, default: true
      add :checked_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end
  end
end
