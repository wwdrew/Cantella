defmodule Cantella.RipLogs.Check do
  @moduledoc "When a Release's rip logs were last read, and from what."

  use Ecto.Schema

  @primary_key {:release_id, :binary_id, autogenerate: false}
  @foreign_key_type :binary_id

  schema "rip_checks" do
    belongs_to :release, Cantella.Catalogue.Release, define_field: false
    # The logs' names, sizes and dates, and the Release's lossless files.
    field :listing, :string
    # The .log files beside them that couldn't be read as rip logs.
    field :unread, {:array, :string}, default: []
    field :stale, :boolean, default: true
    field :checked_at, :utc_datetime

    timestamps(type: :utc_datetime)
  end
end
