defmodule Cantella.Suggestions.Accept do
  @moduledoc false
  # Accept, keep, parse, and turn suggestions into Tagging edits.

  alias Cantella.{Authorization, Repo}
  alias Cantella.Accounts.Scope
  alias Cantella.Catalogue.Release
  alias Cantella.Suggestions
  alias Cantella.Suggestions.KeptValue

  @sources ["discogs", "musicbrainz"]
  @track_ids :track_ids
  @fields [
    :album,
    :album_artist,
    :album_artist_sort,
    :date,
    :original_date,
    :genre,
    :compilation,
    :release_type,
    :release_status,
    :language,
    :script,
    :label,
    :catalog_number,
    :barcode,
    :media,
    :country,
    :discogs_release_id,
    :discogs_master_id,
    :release_mbid,
    :release_group_mbid,
    :album_artist_mbid
  ]
  @track_fields [:title, :artist, :artist_sort, :composer, :discsubtitle, :isrc, :track, :disc]

  @doc """
  The edits accepting `wanted` would make: `%{field => value}`, for those
  still suggested. Each wanted is a field, or `{field, source}` to pick a
  source's value for a conflict. For the Release editor's preview.
  """
  def edits(%Release{} = release, wanted) do
    suggestions = Map.new(Suggestions.for_release(release), &{&1.field, &1})

    for want <- wanted,
        not match?({:track, _, _}, want) and not match?({:track, _, _, _}, want),
        {field, source} = if(is_tuple(want), do: want, else: {want, nil}),
        field != @track_ids,
        %{} = suggestion <- [suggestions[field]],
        value = value(suggestion, source),
        not is_nil(value),
        into: %{},
        do: {field, value}
  end

  @doc """
  Where the values accepting `wanted` would take came from, for Tag
  History's provenance: `%{field => [source]}`, a Track's own fields keyed
  `"<track_id>:<field>"`.
  """
  def accepted(%Release{} = release, wanted) do
    suggestions = Map.new(Suggestions.for_release(release), &{&1.field, &1})

    track_changes =
      if Enum.any?(wanted, &match?({:track, _, _}, &1)) or
           Enum.any?(wanted, &match?({:track, _, _, _}, &1)),
         do:
           release
           |> Suggestions.tracks_for_release()
           |> Enum.flat_map(& &1.changes)
           |> Map.new(&{&1.key, &1}),
         else: %{}

    Enum.reduce(wanted, %{}, fn want, acc ->
      case with_source(want) do
        @track_ids ->
          case suggestions[@track_ids] do
            %{tracks: tracks, sources: sources} ->
              tracks
              |> Map.values()
              |> Enum.flat_map(&Map.keys/1)
              |> Enum.uniq()
              |> Enum.reduce(acc, fn field, a -> Map.put(a, to_string(field), sources) end)

            _ ->
              acc
          end

        {:track, id, field, source} ->
          case track_changes["track:#{id}:#{field}"] do
            nil -> acc
            change -> Map.put(acc, "#{id}:#{field}", sources_of(change, source))
          end

        {field, source} ->
          put_sources(acc, field, suggestions[field], source)

        field ->
          put_sources(acc, field, suggestions[field], nil)
      end
    end)
  end

  defp put_sources(acc, _field, nil, _source), do: acc

  defp put_sources(acc, field, suggestion, source),
    do: Map.put(acc, to_string(field), sources_of(suggestion, source))

  defp sources_of(_suggestion, source) when is_binary(source), do: [source]
  defp sources_of(%{sources: sources}, nil), do: sources

  defp value(%{kind: :conflict, options: options}, source),
    do: Enum.find_value(options, &(source in &1.sources && &1.value))

  defp value(%{theirs: theirs, sources: sources}, source),
    do: if(is_nil(source) or source in sources, do: theirs)

  @doc """
  The Track edits accepting `wanted` would make: `%{track_id => edits}`.
  Wanted Track details are `{:track, track_id, field}` or `{:track,
  track_id, field, source}`; `:track_ids` takes every Track's IDs.
  """
  def track_edits(%Release{} = release, wanted) do
    ids =
      if @track_ids in wanted do
        case Enum.find(Suggestions.track_ids(release), &(&1.field == @track_ids)) do
          %{tracks: tracks} -> tracks
          nil -> %{}
        end
      else
        %{}
      end

    wanted_details = for {:track, _, _, _} = w <- Enum.map(wanted, &with_source/1), do: w

    details =
      if wanted_details == [] do
        %{}
      else
        changes =
          for %{track: track, changes: changes} <- Suggestions.tracks_for_release(release),
              change <- changes,
              into: %{},
              do: {{track.id, change.field}, change}

        for {:track, id, field, source} <- wanted_details,
            %{} = change <- [changes[{id, field}]],
            value = value(change, source),
            not is_nil(value),
            reduce: %{} do
          acc -> Map.update(acc, id, %{field => value}, &Map.put(&1, field, value))
        end
      end

    Map.merge(ids, details, fn _id, a, b -> Map.merge(a, b) end)
  end

  defp with_source({:track, id, field}), do: {:track, id, field, nil}
  defp with_source(want), do: want

  @doc """
  Parses what the Release editor is asked to use: `"label"` or
  `"country:musicbrainz"`, comma-separated.
  """
  def parse_wanted(text) do
    for part <- String.split(text || "", ",", trim: true),
        want = parse_want(String.split(part, ":")),
        want != nil,
        do: want
  end

  defp parse_want(["track", id, name | source]) do
    with field when field != nil <- Enum.find(@track_fields, &(to_string(&1) == name)),
         {:ok, id} <- Ecto.UUID.cast(id) do
      case source do
        [source] when source in @sources -> {:track, id, field, source}
        _ -> {:track, id, field}
      end
    else
      _ -> nil
    end
  end

  defp parse_want([name | source]) do
    case {Enum.find([@track_ids | @fields], &(to_string(&1) == name)), source} do
      {nil, _} -> nil
      {field, [source]} when source in @sources -> {field, source}
      {field, _} -> field
    end
  end

  @doc "Keep mine: the Release's value stays, and isn't flagged again while the values stay."
  def keep(%Scope{} = scope, release_id, "track:" <> _ = key) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         %Release{} = release <- Repo.get(Release, release_id),
         %{} = change <-
           release
           |> Suggestions.tracks_for_release()
           |> Enum.flat_map(& &1.changes)
           |> Enum.find(&(&1.key == key)) do
      kept!(scope, release.id, key, change.ours && to_string(change.ours), change.signature)
    else
      nil -> {:error, :not_found}
      error -> error
    end
  end

  def keep(%Scope{} = scope, release_id, field) when field in @fields do
    with :ok <- Authorization.authorize(scope, :edit_library),
         %Release{} = release <- Repo.get(Release, release_id),
         %{} = suggestion <- Enum.find(Suggestions.for_release(release), &(&1.field == field)) do
      kept!(
        scope,
        release.id,
        to_string(field),
        kept_ours(suggestion.ours),
        suggestion.signature
      )
    else
      nil -> {:error, :not_found}
      error -> error
    end
  end

  defp kept_ours(nil), do: nil
  defp kept_ours(ours) when is_list(ours), do: Enum.join(ours, ";")
  defp kept_ours(true), do: "true"
  defp kept_ours(false), do: "false"
  defp kept_ours(ours), do: to_string(ours)

  defp kept!(scope, release_id, field, ours, signature) do
    Repo.insert!(
      %KeptValue{
        release_id: release_id,
        source: "*",
        field: field,
        ours: ours,
        theirs: signature,
        user_id: scope.user.id
      },
      on_conflict: {:replace, [:ours, :theirs, :user_id, :updated_at]},
      conflict_target: [:release_id, :source, :field]
    )

    Cantella.Discogs.broadcast()
    Cantella.MusicBrainz.broadcast()
  end

  @doc "Accepts or declines a grouping suggestion."
  def group(%Scope{} = scope, release_id, other_id, same?) do
    Cantella.Catalogue.Grouping.settle(
      scope,
      release_id,
      other_id,
      if(same?, do: :same, else: :apart)
    )
  end
end
