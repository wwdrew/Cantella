defmodule Cantella.AcoustID.Fingerprint do
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  @type t :: %__MODULE__{}

  # An audio payload's fingerprint and what AcoustID said of it
  # (Cantella.AcoustID).
  schema "fingerprints" do
    field :audio_hash, :binary
    field :duration, :integer
    field :fingerprint, :string
    field :error, :string
    field :looked_up_at, :utc_datetime
    field :outcome, Ecto.Enum, values: [:identified, :doubtful, :unknown]
    field :acoustid_id, Ecto.UUID
    field :recording_mbid, Ecto.UUID
    field :score, :float
    field :releases, {:array, :map}, default: []
    # Recordings AcoustID offered when it wasn't sure, for an Editor to choose.
    field :alternatives, {:array, :map}, default: []
    # When an Editor chose None of these.
    field :dismissed_at, :utc_datetime

    timestamps(type: :utc_datetime)
  end
end
