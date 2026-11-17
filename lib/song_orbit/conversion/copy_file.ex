defmodule SongOrbit.Conversion.CopyFile do
  @moduledoc """
  A Copy a Conversion makes: its original, where it goes, whether it's
  converted or copied as it is, and the Audio File it became once scanned.
  """
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  schema "conversion_files" do
    belongs_to :conversion, SongOrbit.Conversion.Run
    belongs_to :original_file, SongOrbit.Library.AudioFile
    belongs_to :audio_file, SongOrbit.Library.AudioFile
    belongs_to :storage_root, SongOrbit.Library.StorageRoot
    field :relative_path, :string
    field :action, Ecto.Enum, values: [:convert, :copy]
    field :status, Ecto.Enum, values: [:pending, :done, :failed, :cancelled]
    field :error, :string
    field :done_at, :utc_datetime_usec

    timestamps(type: :utc_datetime_usec)
  end
end
