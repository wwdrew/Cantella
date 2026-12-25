defmodule Cantella.Acquisition.QualityProfile do
  @moduledoc """
  Which qualities a result may be, best first, and the cutoff: the
  quality at which Cantella stops looking for better (#121, decision 6).
  """
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}

  schema "quality_profiles" do
    field :name, :string
    field :qualities, {:array, :string}, default: []
    field :cutoff, :string
    timestamps(type: :utc_datetime_usec)
  end

  def changeset(profile, attrs) do
    profile
    |> cast(attrs, [:name, :qualities, :cutoff])
    |> update_change(:qualities, fn qualities ->
      # Kept in Cantella's order, best first.
      Enum.filter(Cantella.Acquisition.Rules.qualities(), &(&1 in qualities))
    end)
    |> validate_required([:name, :cutoff])
    |> validate_length(:qualities, min: 1, message: "choose at least one")
    |> validate_cutoff()
  end

  defp validate_cutoff(changeset) do
    if get_field(changeset, :cutoff) in (get_field(changeset, :qualities) || []),
      do: changeset,
      else: add_error(changeset, :cutoff, "must be one of the qualities chosen")
  end
end

defmodule Cantella.Acquisition.ReleaseProfile do
  @moduledoc """
  Words a result's title must have (any one of `required`, when there are
  any), mustn't have (`ignored`), or is preferred for (`preferred`, each
  `%{"term", "score"}` adding its score), as Lidarr's Release Profiles.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}

  schema "release_profiles" do
    field :name, :string
    field :required, {:array, :string}, default: []
    field :ignored, {:array, :string}, default: []
    field :preferred, {:array, :map}, default: []
    timestamps(type: :utc_datetime_usec)
  end

  def changeset(profile, attrs) do
    profile
    |> cast(attrs, [:name, :required, :ignored, :preferred])
    |> validate_required([:name])
  end
end

defmodule Cantella.Acquisition.MetadataProfile do
  @moduledoc "Which kinds of Discography entry count: albums, EPs, singles and so on."
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}

  schema "metadata_profiles" do
    field :name, :string
    field :kinds, {:array, :string}, default: []
    timestamps(type: :utc_datetime_usec)
  end

  def changeset(profile, attrs) do
    profile
    |> cast(attrs, [:name, :kinds])
    |> validate_required([:name])
    |> validate_subset(:kinds, Enum.map(Cantella.Discogs.Item.kinds(), &to_string/1))
    |> validate_length(:kinds, min: 1, message: "choose at least one")
  end
end

defmodule Cantella.Acquisition.ArtistSetting do
  @moduledoc """
  An Artist's own acquisition settings (#121): what of theirs is Wanted,
  as Lidarr's monitoring options (`"all"` missing entries the Metadata
  Profile counts, `"future"` ones that appear from now on, `"latest"`,
  or `"none"`), and profiles and Lossless and Lossy libraries (#132)
  overriding the library's.
  """
  use Ecto.Schema

  @primary_key {:artist_id, :binary_id, autogenerate: false}
  @foreign_key_type :binary_id

  @modes ~w(none all future latest)
  def modes, do: @modes

  schema "artist_acquisition" do
    field :wanted_mode, :string, default: "none"
    field :wanted_mode_at, :utc_datetime_usec
    belongs_to :set_by, Cantella.Accounts.User
    belongs_to :quality_profile, Cantella.Acquisition.QualityProfile
    belongs_to :release_profile, Cantella.Acquisition.ReleaseProfile
    belongs_to :metadata_profile, Cantella.Acquisition.MetadataProfile
    # Where this Artist's imports go, by kind (#132); nil for the library's.
    belongs_to :lossless_root, Cantella.Library.StorageRoot
    belongs_to :lossy_root, Cantella.Library.StorageRoot
    timestamps(type: :utc_datetime_usec)
  end
end

defmodule Cantella.Acquisition.Wanted do
  @moduledoc """
  A Discography entry, or one edition of it, that Cantella should
  download (#121, decision 5). Wanting it approves downloading it. It's
  fulfilled once an Import brings it into the library.
  """
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  @type t :: %__MODULE__{}

  schema "wanted" do
    belongs_to :artist, Cantella.Catalogue.Artist
    field :source, :string
    field :item_type, :string
    field :item_id, :string
    field :title, :string
    field :year, :integer
    field :edition_type, :string
    field :edition_id, :string
    field :edition_title, :string
    belongs_to :added_by, Cantella.Accounts.User
    field :searched_at, :utc_datetime_usec
    # What the last search came to, in words.
    field :last_result, :string
    field :fulfilled_at, :utc_datetime_usec
    field :soulseek_searched_at, :utc_datetime_usec
    # Held below the cutoff (#124): as this Release, at this quality.
    belongs_to :release, Cantella.Catalogue.Release
    field :held_quality, :string
    timestamps(type: :utc_datetime_usec)
  end

  @doc "The Download target this entry stands for."
  def target(%__MODULE__{} = wanted) do
    %{
      artist_id: wanted.artist_id,
      wanted_id: wanted.id,
      target_source: wanted.source,
      target_type: wanted.item_type,
      target_id: wanted.item_id,
      target_title: wanted.title,
      edition_type: wanted.edition_type,
      edition_id: wanted.edition_id,
      edition_title: wanted.edition_title
    }
  end
end
