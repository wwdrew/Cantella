defmodule Cantella.Conversion.Run do
  @moduledoc "One approved Conversion of a Release's files into a Storage Root."
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  schema "conversions" do
    belongs_to :user, Cantella.Accounts.User
    belongs_to :release, Cantella.Catalogue.Release
    belongs_to :storage_root, Cantella.Library.StorageRoot
    field :format, :string
    # The AAC encoder and the quality settings used, as they were.
    field :encoder, :string
    field :settings, :map, default: %{}
    # Conversions approved together share one.
    field :batch_id, :binary_id
    field :status, Ecto.Enum, values: [:running, :done, :failed, :cancelled]
    field :finished_at, :utc_datetime_usec
    has_many :files, Cantella.Conversion.CopyFile, foreign_key: :conversion_id

    timestamps(type: :utc_datetime_usec)
  end
end
