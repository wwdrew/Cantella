defmodule SongOrbit.Library.AudioFile do
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  @type t :: %__MODULE__{}

  @formats [:flac, :mp3, :m4a]

  schema "audio_files" do
    belongs_to :storage_root, SongOrbit.Library.StorageRoot
    field :relative_path, :string
    field :format, Ecto.Enum, values: @formats
    field :size, :integer
    field :mtime, :utc_datetime
    field :last_seen_at, :utc_datetime_usec
    # Set when a complete Scan no longer finds the file. Cleared if it reappears.
    field :missing_since, :utc_datetime

    timestamps(type: :utc_datetime)
  end

  @doc "The format for a file name, or nil if SongOrbit doesn't manage it."
  def format_for(name) do
    case name |> Path.extname() |> String.downcase() do
      ".flac" -> :flac
      ".mp3" -> :mp3
      ".m4a" -> :m4a
      _ -> nil
    end
  end
end
