defmodule Cantella.Catalogue.Completeness do
  @moduledoc """
  How complete the library's metadata is (#150): for each field, which
  Releases lack it, and, for fields held in every file's tags, which hold
  it differently from file to file.

  Read from the files' tags as they are on disk. A Track field counts the
  Release when any of its Tracks lacks it. Uncatalogued Releases are left
  out of edition details and links, which no catalogue will ever give them.
  """

  import Ecto.Query

  alias Cantella.{Authorization, ExternalLink, Repo, Tagging}
  alias Cantella.Accounts.Scope
  alias Cantella.Catalogue.{Release, TagFields, Track}
  alias Cantella.Library.AudioFile

  @groups [
    release: [:date, :original_date, :genre, :album_artist],
    edition: TagFields.edition_fields(),
    track: [:title, :artist, :track],
    link: [:musicbrainz, :discogs]
  ]

  @doc "The groups and their fields, in the order they're shown."
  def groups, do: @groups

  @doc "Every field counted, as the strings the Releases list filters on."
  def field_names, do: for({_group, fields} <- @groups, field <- fields, do: to_string(field))

  @doc """
  The report: `%{releases: count, fields: [%{group, field, of, missing,
  mixed}]}`, where `missing` and `mixed` are sets of Release ids (`mixed`
  is nil for fields that can't be), and `of` how many Releases the field
  is counted over.
  """
  def report(%Scope{} = scope) do
    with :ok <- Authorization.authorize(scope, :view_library) do
      releases = Repo.all(from r in Release, select: {r.id, not is_nil(r.uncatalogued_kind)})
      uncatalogued = for {id, true} <- releases, into: MapSet.new(), do: id
      all = MapSet.new(releases, &elem(&1, 0))
      catalogued = MapSet.difference(all, uncatalogued)
      files = files_by_release()
      linked = linked()

      fields =
        for {group, fields} <- @groups, field <- fields do
          over = if group in [:edition, :link], do: catalogued, else: all
          {missing, mixed} = count(group, field, over, files, linked)
          %{group: group, field: field, of: MapSet.size(over), missing: missing, mixed: mixed}
        end

      {:ok, %{releases: MapSet.size(all), fields: fields}}
    end
  end

  @doc "The ids of the Releases missing (`:missing`) or mixed (`:mixed`) on a field."
  def release_ids(%Scope{} = scope, which, field) when which in [:missing, :mixed] do
    with {:ok, %{fields: fields}} <- report(scope) do
      case Enum.find(fields, &(to_string(&1.field) == field)) do
        nil -> {:ok, []}
        found -> {:ok, MapSet.to_list(Map.fetch!(found, which) || MapSet.new())}
      end
    end
  end

  # Release id => [{track_id, tag values}] for each present file.
  defp files_by_release do
    Repo.all(
      from f in AudioFile,
        join: t in Track,
        on: f.track_id == t.id,
        where: is_nil(f.missing_since),
        select: {t.release_id, t.id, f.tags}
    )
    |> Enum.group_by(&elem(&1, 0), fn {_release, track, tags} ->
      {track, Tagging.tag_values(%AudioFile{tags: tags})}
    end)
  end

  defp linked do
    Repo.all(
      from l in ExternalLink,
        where: l.subject_type == "release" and l.status == :linked,
        select: {l.source, l.subject_id}
    )
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Map.new(fn {source, ids} -> {source, MapSet.new(ids)} end)
  end

  defp count(:link, field, over, _files, linked) do
    has = Map.get(linked, to_string(field), MapSet.new())
    {MapSet.difference(over, has), nil}
  end

  defp count(:track, field, over, files, _linked) do
    missing =
      for id <- over,
          tracks = Enum.group_by(files[id] || [], &elem(&1, 0), &elem(&1, 1)),
          Enum.any?(tracks, fn {_track, values} -> Enum.all?(values, &blank?(field, &1)) end),
          into: MapSet.new(),
          do: id

    {missing, nil}
  end

  defp count(_group, field, over, files, _linked) do
    Enum.reduce(over, {MapSet.new(), MapSet.new()}, fn id, {missing, mixed} ->
      shown = (files[id] || []) |> Enum.map(fn {_track, values} -> key(field, values) end)

      cond do
        Enum.all?(shown, &is_nil/1) -> {MapSet.put(missing, id), mixed}
        shown |> Enum.uniq() |> length() > 1 -> {missing, MapSet.put(mixed, id)}
        true -> {missing, mixed}
      end
    end)
  end

  defp blank?(field, values), do: is_nil(key(field, values))

  defp key(:track, values), do: elem(values.track, 0)

  # As the Release editor tells values apart, so "Mixed" means the same there.
  defp key(field, values) do
    case Tagging.shown(field, values[field]) do
      nil -> nil
      shown -> shown |> String.trim() |> then(&if(&1 == "", do: nil, else: &1))
    end
  end
end
