defmodule Cantella.Acquisition.Download do
  @moduledoc """
  One grabbed result (#119), from being sent to a Download Client until it
  finishes or fails. What it was grabbed for travels with it, so its
  Import can check the files against that.
  """
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  @statuses [:queued, :downloading, :paused, :completed, :failed, :removed]
  def statuses, do: @statuses

  @doc "Statuses still being watched in the client."
  def active, do: [:queued, :downloading, :paused]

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

    timestamps(type: :utc_datetime_usec)
  end
end
