defmodule SongOrbit.RipLogs.Log do
  @moduledoc """
  One rip log session in a Release's folder, as read (`Parser`), placed on
  the disc whose files fit it, or with why it couldn't be.
  """

  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  schema "rip_logs" do
    belongs_to :release, SongOrbit.Catalogue.Release
    field :path, :string
    field :session, :integer, default: 0
    field :ripper, :string
    field :version, :string
    field :language, :string
    field :signature, Ecto.Enum, values: [:signed, :edited, :unsigned]
    field :ripped_at, :string
    field :drive, :string
    field :read_offset, :integer
    field :secure, :boolean
    field :gap_handling, :string
    field :range, :boolean, default: false
    field :toc, {:array, :map}, default: []
    # Each as `Parser` reads it, plus "audio_file_ids" once placed.
    field :tracks, {:array, :map}, default: []
    field :image, :map
    field :disc_number, :integer
    field :audio_tracks, :integer
    field :crc_counts_silence, :boolean, default: true
    field :unplaced, :string
    field :problems, {:array, :string}, default: []

    timestamps(type: :utc_datetime)
  end
end
