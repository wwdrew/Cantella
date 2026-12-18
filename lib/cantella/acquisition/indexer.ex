defmodule Cantella.Acquisition.Indexer do
  @moduledoc """
  An indexer Cantella searches, with Cantella's own backing off of it
  when its searches fail: one of Prowlarr's, as last read from Prowlarr
  (#119), or a Torznab or Newznab indexer added directly (#125), as
  Lidarr adds them.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  @type t :: %__MODULE__{}

  schema "acquisition_indexers" do
    field :prowlarr_id, :integer
    field :kind, :string, default: "prowlarr"
    field :url, :string
    field :api_path, :string, default: "/api"
    field :api_key, Cantella.Encrypted, redact: true
    field :name, :string
    field :protocol, :string
    field :priority, :integer, default: 25
    field :enabled, :boolean, default: true
    field :music_search, :boolean, default: false
    field :categories, {:array, :integer}, default: []
    field :failures, :integer, default: 0
    field :failing_since, :utc_datetime_usec
    field :backoff_until, :utc_datetime_usec
    field :last_error, :string
    field :seen_at, :utc_datetime_usec

    timestamps(type: :utc_datetime_usec)
  end

  @doc "Whether it was added directly, rather than read from Prowlarr."
  def direct?(%__MODULE__{kind: kind}), do: kind in ~w(torznab newznab)

  @doc "A kind's name as people know it."
  def kind_name("torznab"), do: "Torznab"
  def kind_name("newznab"), do: "Newznab"
  def kind_name(_), do: "Prowlarr"

  @doc """
  Saving one added directly. A blank API key keeps the saved one, as the
  form never shows it back.
  """
  def changeset(indexer, attrs) do
    attrs = if Map.get(attrs, "api_key") == "", do: Map.delete(attrs, "api_key"), else: attrs

    indexer
    |> cast(attrs, [:kind, :name, :url, :api_path, :api_key, :priority, :enabled])
    |> validate_required([:kind, :name, :url, :api_path])
    |> validate_inclusion(:kind, ~w(torznab newznab))
    |> validate_format(:url, ~r{^https?://[^/\s]+},
      message: "must start with http:// or https://"
    )
    |> update_change(:url, &String.trim_trailing(&1, "/"))
    |> update_change(:api_path, &("/" <> String.trim(&1, "/")))
    |> validate_number(:priority, greater_than_or_equal_to: 1, less_than_or_equal_to: 50)
    |> then(&put_change(&1, :protocol, protocol(get_field(&1, :kind))))
  end

  defp protocol("torznab"), do: "torrent"
  defp protocol(_), do: "usenet"

  @doc "Where its Torznab or Newznab API is."
  def endpoint(%__MODULE__{} = indexer), do: indexer.url <> indexer.api_path

  @doc "Whether it lists music: any category in Torznab's Audio range."
  def music?(%__MODULE__{categories: categories}), do: Enum.any?(categories, &(&1 in 3000..3999))

  @doc "Whether it's backed off at `now`."
  def backed_off?(%__MODULE__{backoff_until: nil}, _now), do: false
  def backed_off?(%__MODULE__{backoff_until: until}, now), do: DateTime.compare(until, now) == :gt
end
