defmodule SongOrbit.Catalogue.FieldProvenance do
  @moduledoc """
  Where one catalogue field's value came from (spec §5, MetadataFieldProvenance).

  For now every value is `"imported"` from embedded tags, with the Audio
  File it was read from. Provider-supplied and manually edited values, and
  `protected` overrides, come with identification and editing.
  """
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  schema "metadata_field_provenances" do
    field :subject_type, :string
    field :subject_id, :binary_id
    field :field, :string
    field :source, :string
    belongs_to :audio_file, SongOrbit.Library.AudioFile
    field :value, :string
    field :previous_value, :string
    field :protected, :boolean, default: false

    timestamps(type: :utc_datetime)
  end
end
