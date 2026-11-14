defmodule SongOrbit.Tagging.TagChangeFile do
  @moduledoc """
  What a Tag Change does to one Audio File, and how writing it went:
  `:pending` (waiting for its job), `:written`, `:unwritten` (couldn't be
  written, with the reason in `error`: an Unwritten Tag Change),
  `:conflict` (its tags changed elsewhere meanwhile) or `:discarded`.
  """
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  @type t :: %__MODULE__{}

  schema "tag_change_files" do
    belongs_to :tag_change, SongOrbit.Tagging.TagChange
    belongs_to :audio_file, SongOrbit.Library.AudioFile
    field :tag_format, :string
    # field => %{"old" => shown value, "new" => shown value}
    field :fields, :map
    # field => value as edited (see Tagging.Pending)
    field :changes, :map, default: %{}
    # field => the file's value before this change
    field :previous, :map, default: %{}
    # %{"set" => %{key => [values]}, "delete" => [keys]}
    field :instructions, :map

    field :status, Ecto.Enum,
      values: [:pending, :written, :unwritten, :conflict, :discarded],
      default: :pending

    field :error, :string
    belongs_to :before_snapshot, SongOrbit.TagSnapshots.TagSnapshot
    belongs_to :after_snapshot, SongOrbit.TagSnapshots.TagSnapshot
    # Set when the change puts the file back to a Tag Snapshot, byte for byte.
    belongs_to :restore_snapshot, SongOrbit.TagSnapshots.TagSnapshot

    timestamps(type: :utc_datetime_usec)
  end
end
