defmodule SongOrbit.ReplayGain.Set do
  @moduledoc """
  One Release's files of one kind in one Storage Root, measured together
  (#97): each file's integrated loudness (LUFS) and true peak (a ratio of
  full scale), and the album's over all of them.
  """

  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  schema "replaygain_sets" do
    belongs_to :release, SongOrbit.Catalogue.Release
    belongs_to :storage_root, SongOrbit.Library.StorageRoot
    field :kind, :string
    field :audio_key, :string
    field :files, :map, default: %{}
    field :album_lufs, :float
    field :album_peak, :float
    field :tracks, :integer, default: 0
    field :release_tracks, :integer, default: 0
    field :error, :string
    field :status, Ecto.Enum, values: [:missing, :outdated, :current]
    field :status_at, :utc_datetime
    field :copies, :boolean, default: false
    field :measured_at, :utc_datetime

    timestamps(type: :utc_datetime)
  end
end
