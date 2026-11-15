defmodule SongOrbit.Library.AudioFileVersion do
  @moduledoc """
  One recorded change to an Audio File. Versions are only ever added.

    * `:first_seen` - hashed for the first time; carries the baseline Tag Snapshot
    * `:moved` - found at a new path with the same Audio Payload
    * `:tags_changed` - same Audio Payload, different file; carries a Tag Snapshot
    * `:audio_changed` - different Audio Payload; flagged for review
    * `:audio_reviewed` - someone accepted an audio change
    * `:missing` / `:found` - a Scan stopped or started finding it again
    * `:tags_written` - SongOrbit wrote a Tag Change to it; carries the new
      Tag Snapshot and `%{"tag_change_id" => id}`
    * `:renamed` - SongOrbit renamed it to its Naming Pattern;
      `%{"from" => old path, "rename_id" => id}`
  """
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  @type t :: %__MODULE__{}

  @kinds [
    :first_seen,
    :moved,
    :tags_changed,
    :audio_changed,
    :audio_reviewed,
    :missing,
    :found,
    :tags_written,
    :renamed
  ]

  schema "audio_file_versions" do
    belongs_to :audio_file, SongOrbit.Library.AudioFile
    field :kind, Ecto.Enum, values: @kinds
    # Where the file was when this happened, relative to its Storage Root.
    field :relative_path, :string
    # Kind-specific, e.g. %{"from" => "old/path.flac"} for :moved.
    field :details, :map, default: %{}
    belongs_to :tag_snapshot, SongOrbit.TagSnapshots.TagSnapshot

    timestamps(type: :utc_datetime_usec, updated_at: false)
  end
end
