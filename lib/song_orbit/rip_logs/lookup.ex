defmodule SongOrbit.RipLogs.Lookup do
  @moduledoc """
  What AccurateRip and CTDB said of one disc, by its table of contents
  (`Databases.ctdb_toc/2`, joined by colons). Each answer is `%{"status"
  => "found", ...}` with AccurateRip's `"submissions"` or CTDB's
  `"entries"`; `"not_found"` when it doesn't know the pressing;
  `"unavailable"` when it didn't answer; `"off"` when it's switched off.
  """

  use Ecto.Schema

  @primary_key {:toc, :string, autogenerate: false}

  schema "rip_lookups" do
    field :accuraterip, :map, default: %{}
    field :ctdb, :map, default: %{}
    field :fetched_at, :utc_datetime

    timestamps(type: :utc_datetime)
  end
end
