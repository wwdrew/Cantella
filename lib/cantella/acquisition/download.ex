defmodule Cantella.Acquisition.Download do
  @moduledoc """
  One grabbed result (#119), from being sent to a Download Client until it
  finishes or fails. What it was grabbed for travels with it, so its
  Import can check the files against that.
  """
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  @type t :: %__MODULE__{}

  # After :completed, an Import (#120): :checking its files against what
  # was wanted, :waiting for an Editor when it isn't a sure match,
  # :importing once placed in the library, then :imported; or :ignored.
  @statuses [
    :queued,
    :downloading,
    :paused,
    :completed,
    :checking,
    :waiting,
    :importing,
    :imported,
    :ignored,
    :failed,
    :removed
  ]
  def statuses, do: @statuses

  @doc "Statuses still being downloaded in the client."
  def active, do: [:queued, :downloading, :paused]

  @doc "Statuses that are finished with, shown in History."
  def finished, do: [:imported, :ignored, :failed, :removed]

  schema "downloads" do
    belongs_to :download_client, Cantella.Acquisition.DownloadClient
    field :client_ref, :string
    field :title, :string
    field :protocol, :string
    field :indexer, :string
    belongs_to :indexer_record, Cantella.Acquisition.Indexer, foreign_key: :indexer_id
    field :guid, :string
    field :info_url, :string
    field :size, :integer

    belongs_to :artist, Cantella.Catalogue.Artist
    field :target_source, :string
    field :target_type, :string
    field :target_id, :string
    field :target_title, :string
    field :edition_type, :string
    field :edition_id, :string
    field :edition_title, :string

    field :status, Ecto.Enum, values: @statuses
    field :progress, :float, default: 0.0
    field :size_left, :integer
    field :eta_seconds, :integer
    field :client_status, :string
    field :remote_path, :string
    field :local_path, :string
    field :error, :string

    belongs_to :grabbed_by, Cantella.Accounts.User
    field :completed_at, :utc_datetime_usec
    belongs_to :wanted, Cantella.Acquisition.Wanted
    # Grabbed by Cantella itself, for its Wanted entry.
    field :automatic, :boolean, default: false

    # Each audio file in it, as `Import` read it: `path`, `duration_ms`,
    # `tags`, `recording_id`, `acoustid_id`, `track` (its place in the
    # match) and, once placed, `dest` (relative to the Storage Root).
    field :files, {:array, :map}, default: []
    # The MusicBrainz release it was matched to; see `Import.match/2`.
    field :match, :map
    field :problems, {:array, :string}, default: []
    belongs_to :storage_root, Cantella.Library.StorageRoot
    belongs_to :release, Cantella.Catalogue.Release
    belongs_to :tag_change, Cantella.Tagging.TagChange
    belongs_to :decided_by, Cantella.Accounts.User
    field :imported_at, :utc_datetime_usec
    field :cleared_at, :utc_datetime_usec
    # When it last got further, for telling it's stalled (#123).
    field :progress_at, :utc_datetime_usec
    # Soulseek files asked for again after failing (#134).
    field :retries, :integer, default: 0
    # Imported as it is, as an Uncatalogued Release of this kind (#122).
    field :uncatalogued_kind, :string
    # An upgrade (#124): the quality it was held at before, and as which
    # Release; shown in Needs attention until dismissed.
    field :upgrade_from, :string
    belongs_to :upgrade_release, Cantella.Catalogue.Release
    field :notice_dismissed_at, :utc_datetime_usec

    timestamps(type: :utc_datetime_usec)
  end
end
