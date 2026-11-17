defmodule SongOrbit.RipLogs.Check do
  @moduledoc "When a Release's rip logs were last read, and from what."

  use Ecto.Schema

  @primary_key {:release_id, :binary_id, autogenerate: false}
  @foreign_key_type :binary_id

  schema "rip_checks" do
    belongs_to :release, SongOrbit.Catalogue.Release, define_field: false
    # The logs' names, sizes and dates, and the Release's lossless files.
    field :listing, :string
    field :stale, :boolean, default: true
    field :checked_at, :utc_datetime

    timestamps(type: :utc_datetime)
  end
end
