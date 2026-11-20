defmodule Cantella.TagSnapshots.TagSnapshot do
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  @type t :: %__MODULE__{}

  schema "tag_snapshots" do
    belongs_to :audio_file, Cantella.Library.AudioFile
    # :baseline is the first sight of a file; :tags_changed and
    # :audio_changed are taken when a rescan finds the file changed.
    field :kind, Ecto.Enum, values: [:baseline, :tags_changed, :audio_changed]
    field :container, Ecto.Enum, values: [:flac, :mp3, :mp4, :ogg, :wav, :aiff, :wv]

    # The file as it was: restoring must reproduce exactly these bytes.
    field :file_size, :integer
    field :file_hash, :binary
    # Restore is only allowed onto a file whose Audio Payload has this hash.
    field :audio_hash, :binary
    # Where the skeleton lives in the SkeletonStore.
    field :skeleton_hash, :binary
    field :skeleton_size, :integer

    timestamps(type: :utc_datetime, updated_at: false)
  end
end
