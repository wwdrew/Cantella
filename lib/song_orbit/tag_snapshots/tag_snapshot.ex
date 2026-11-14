defmodule SongOrbit.TagSnapshots.TagSnapshot do
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  @type t :: %__MODULE__{}

  schema "tag_snapshots" do
    belongs_to :audio_file, SongOrbit.Library.AudioFile
    # :baseline is the first sight of a file. Later kinds (before a write,
    # after an outside change) come with tag writing and rescans.
    field :kind, Ecto.Enum, values: [:baseline]
    field :container, Ecto.Enum, values: [:flac, :mp3, :mp4]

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
