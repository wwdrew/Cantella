defmodule SongOrbit.RipLogs.Verification do
  @moduledoc """
  One Audio File checked against the rip logs that describe it (#22,
  decision 1): `:matches` when its audio is bit for bit what a log says
  came off the disc, `:mismatch` when it differs from every log, and
  `:unverifiable` when there's nothing to compare (not CD audio, or a log
  without checksums). `comparisons` holds, per log, each checksum the log
  gave beside the one computed now.
  """

  use Ecto.Schema

  @primary_key {:audio_file_id, :binary_id, autogenerate: false}
  @foreign_key_type :binary_id

  schema "rip_verifications" do
    belongs_to :audio_file, SongOrbit.Library.AudioFile, define_field: false
    belongs_to :release, SongOrbit.Catalogue.Release
    field :verdict, Ecto.Enum, values: [:matches, :mismatch, :unverifiable]
    # The log it matched, or the one it was compared with.
    belongs_to :rip_log, SongOrbit.RipLogs.Log
    field :audio_hash, :binary
    field :computed, :map, default: %{}
    field :comparisons, {:array, :map}, default: []
    field :reason, :string
    field :checked_at, :utc_datetime

    timestamps(type: :utc_datetime)
  end
end
