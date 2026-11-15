defmodule SongOrbit.Renaming.Rename do
  @moduledoc """
  One Rename (ADR-0010): a Release's files moved to where their Naming
  Pattern puts them, or an undo of an earlier Rename.
  """
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  @type t :: %__MODULE__{}

  schema "renames" do
    field :kind, Ecto.Enum, values: [:rename, :undo]
    # e.g. "Blackjazz: 9 files"
    field :summary, :string
    # :interrupted when SongOrbit stopped part way, until someone finishes
    # or undoes it.
    field :status, Ecto.Enum,
      values: [:pending, :running, :completed, :interrupted],
      default: :pending

    belongs_to :release, SongOrbit.Catalogue.Release
    belongs_to :user, SongOrbit.Accounts.User
    belongs_to :undo_of, __MODULE__
    has_many :undone_by, __MODULE__, foreign_key: :undo_of_id
    # %{"removed_folders" => [paths relative to their Storage Root]}
    field :details, :map, default: %{}
    has_many :files, SongOrbit.Renaming.RenameFile

    timestamps(type: :utc_datetime_usec)
  end
end
