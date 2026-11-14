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

    # Technical info, from ffprobe.
    field :container, :string
    field :codec, :string
    field :bitrate, :integer
    field :sample_rate, :integer
    field :bit_depth, :integer
    field :channels, :integer
    field :duration_ms, :integer

    # Embedded tags exactly as mutagen reports them: key => [value]. Pictures
    # are summaries (type, mime, size, dimensions), never the image bytes.
    field :tag_format, :string
    field :tags, :map, default: %{}
    field :pictures, {:array, :map}, default: []

    # When the details above were read. Cleared when a Scan sees the file's
    # size or mtime change, so it is read again.
    field :inspected_at, :utc_datetime
    field :inspection_error, :string

    # From the last time the file was read. The Audio Payload hash survives
    # tag edits; the file hash doesn't. Set with the baseline Tag Snapshot.
    field :file_hash, :binary
    field :audio_hash, :binary
    # Why no Tag Snapshot could be taken. Tags are never written without one.
    field :snapshot_error, :string
    # Set when a rescan finds different audio at this path, until reviewed.
    field :audio_changed_at, :utc_datetime

    has_many :versions, SongOrbit.Library.AudioFileVersion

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

  # Where each tag format keeps common fields. Vorbis keys are matched
  # case-insensitively; ID3 and MP4 keys are exact.
  @tag_keys %{
    title: ["title", "TIT2", "©nam"],
    artist: ["artist", "TPE1", "©ART"]
  }

  @doc "The first value of a common tag, whatever the tag format, or nil."
  def tag(%__MODULE__{tags: tags}, field) do
    keys = Map.fetch!(@tag_keys, field)

    Enum.find_value(tags, fn {key, values} ->
      if key in keys or String.downcase(key) in keys, do: List.first(values)
    end)
  end
end
