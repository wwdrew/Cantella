defmodule Cantella.Tagging.TagChange do
  @moduledoc "One approved edit to embedded tags across a set of Audio Files (ADR-0009)."
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  @type t :: %__MODULE__{}

  schema "tag_changes" do
    # :undo and :revert reverse earlier changes field by field; :restore
    # puts files back to a Tag Snapshot; :outside_edit is an edit made in
    # another tool, found by a Scan.
    # :artist_edit renames an Artist wherever it's credited; :move moves
    # tracks to another Release. :artwork is an Artwork Change: embedded
    # pictures, with folder images in details["folder"]. :copy_update brings
    # Copies' tags into line with their originals (#37), and :replaygain
    # writes measured ReplayGain (#97); both undone by putting each file
    # back to its Tag Snapshot from before.
    field :kind, Ecto.Enum,
      values: [
        :release_edit,
        :artist_edit,
        :move,
        # Files in no album added to a Release.
        :add_files,
        :undo,
        :revert,
        :restore,
        :outside_edit,
        :artwork,
        :copy_update,
        :replaygain,
        :import,
        # An unplaced file placed on a MusicBrainz release from AcoustID.
        :identify,
        # One field set across an Artist's, album's or Release's files.
        :bulk_edit
      ]

    # e.g. "Blackjazz: album artist, genre"
    field :summary, :string
    field :status, Ecto.Enum, values: [:pending, :running, :completed], default: :pending
    belongs_to :release, Cantella.Catalogue.Release
    belongs_to :artist, Cantella.Catalogue.Artist
    # Kind-specific, e.g. %{"name" => new name} for an :artist_edit, or
    # %{"to" => Release id or nil for a new one, "to_title" => title} for a :move.
    field :details, :map, default: %{}
    belongs_to :user, Cantella.Accounts.User
    has_many :files, Cantella.Tagging.TagChangeFile

    timestamps(type: :utc_datetime_usec)
  end
end
