defmodule SongOrbit.Renaming.RenameFile do
  @moduledoc """
  What a Rename does to one file: an Audio File, or (with no Audio File)
  another file or folder that follows its folder's audio. `:pending`
  (waiting for its job), `:renamed`, `:skipped` (left where it is, with the
  `reason`) or `:failed` (tried, and the `reason` it didn't work).
  """
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  @type t :: %__MODULE__{}

  schema "rename_files" do
    belongs_to :rename, SongOrbit.Renaming.Rename
    belongs_to :storage_root, SongOrbit.Library.StorageRoot
    belongs_to :audio_file, SongOrbit.Library.AudioFile
    # Relative to the Storage Root. `to_path` is nil when there's nowhere
    # to put it, e.g. the pattern gave it an empty name.
    field :from_path, :string
    field :to_path, :string
    field :status, Ecto.Enum, values: [:pending, :renamed, :skipped, :failed], default: :pending
    field :reason, :string

    timestamps(type: :utc_datetime_usec)
  end
end
