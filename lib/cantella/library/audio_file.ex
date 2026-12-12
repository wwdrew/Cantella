defmodule Cantella.Library.AudioFile do
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  @type t :: %__MODULE__{}

  @formats [:flac, :mp3, :m4a, :ogg, :opus, :wav, :aiff, :wv]

  schema "audio_files" do
    belongs_to :storage_root, Cantella.Library.StorageRoot
    field :relative_path, :string
    field :format, Ecto.Enum, values: @formats
    field :size, :integer
    field :mtime, :utc_datetime
    field :last_seen_at, :utc_datetime_usec
    # When the Scan that first found it started.
    field :first_seen_at, :utc_datetime_usec, read_after_writes: true
    # Set when a complete Scan no longer finds the file. Cleared if it reappears.
    field :missing_since, :utc_datetime
    # Moved to the Recycle Bin (#124): gone, so missing, but not to be
    # looked for.
    field :recycled_at, :utc_datetime_usec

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
    # Cantella.Integrity: when it was last checked, and what was wrong.
    field :integrity_checked_at, :utc_datetime
    field :integrity_problem, :string
    # Why no Tag Snapshot could be taken. Tags are never written without one.
    field :snapshot_error, :string
    # Set when a rescan finds different audio at this path, until reviewed.
    field :audio_changed_at, :utc_datetime

    has_many :versions, Cantella.Library.AudioFileVersion

    # The catalogue's view of this file, built from its tags. Cleared
    # whenever the file is read again, so it is rebuilt.
    belongs_to :track, Cantella.Catalogue.Track
    belongs_to :recording, Cantella.Catalogue.Recording
    field :catalogued_at, :utc_datetime

    timestamps(type: :utc_datetime)
  end

  @doc "The format for a file name, or nil if Cantella doesn't manage it."
  def format_for(name) do
    case name |> Path.extname() |> String.downcase() do
      ".flac" -> :flac
      ".mp3" -> :mp3
      ".m4a" -> :m4a
      ext when ext in [".ogg", ".oga"] -> :ogg
      ".opus" -> :opus
      ".wav" -> :wav
      ext when ext in [".aif", ".aiff", ".aifc"] -> :aiff
      # .wvc is a WavPack correction file, not audio.
      ".wv" -> :wv
      _ -> nil
    end
  end
end
