defmodule SongOrbit.Suggestions do
  @moduledoc """
  Suggested values: what linked sources (Discogs, MusicBrainz) hold for a
  Release's Edition details and IDs that the Release leaves empty (a gap)
  or holds differently (a difference). Each source adds its own
  (ADR-0011), and each works without the other.

  A field is one suggestion however many sources hold it (#66, decision
  4): sources that agree are named together; sources that disagree with
  each other make a conflict, which an Editor settles by picking one.

  Nothing is written until an Editor accepts, through the usual preview,
  and the file's value always stands until then. "Keep mine" covers the
  field for every source and stops it being suggested again while the
  values stay as they were. An ID is only ever suggested where the files
  carry none.

  Suggestions are worked out from the sources' last answers each time, so
  they never go stale: one the files now agree with simply disappears.
  """

  import Ecto.Query

  alias SongOrbit.{Authorization, Editions, ExternalLink, Repo}
  alias SongOrbit.Accounts.Scope
  alias SongOrbit.Catalogue.{Release, ReleaseGroupChoice}
  alias SongOrbit.Suggestions.KeptValue

  @sources ["discogs", "musicbrainz"]
  # Every Track's MusicBrainz recording and AcoustID IDs, as one suggestion.
  @track_ids :track_ids
  @fields [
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
  @ids [
    :discogs_release_id,
    :discogs_master_id,
    :release_mbid,
    :release_group_mbid,
    :album_artist_mbid
  ]

  @doc "The fields a source can suggest, in the order they're shown."
  def fields, do: @fields

  @doc "A source's name, as shown."
  defdelegate source_name(source), to: Editions

  ## Reading

  @doc """
  A Release's Suggested values: `%{field, ours, theirs, kind, sources,
  options}`. `kind` is `:gap` or `:differs` with `theirs` the one value
  and `sources` naming every source that holds it, or `:conflict` when
  sources disagree with each other, with `options` (`%{value, sources}`)
  to pick from.
  """
  def for_release(%Release{} = release) do
    links = links([release.id])
    kept = kept([release.id])
    suggest(Repo.preload(release, :artist), links[release.id], kept) ++ track_ids(release)
  end

  @doc """
  Every Release with Suggested values waiting, by title: `%{release,
  suggestions}`. Editors only.
  """
  def waiting(%Scope{} = scope) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      links = links(:all)
      ids = Enum.uniq(Map.keys(links) ++ identified_release_ids())
      kept = kept(ids)

      {:ok,
       Repo.all(
         from r in Release,
           where: r.id in ^ids,
           order_by: r.title,
           preload: :artist
       )
       |> Enum.map(&%{release: &1, suggestions: suggest(&1, links[&1.id], kept) ++ track_ids(&1)})
       |> Enum.reject(&(&1.suggestions == []))}
    end
  end

  # Release id => its linked links holding what their sources say.
  defp links(ids) do
    query =
      from l in ExternalLink,
        where: l.subject_type == "release" and l.source in ^@sources and l.status == :linked,
        where: fragment("? \\? 'facts'", l.details),
        order_by: l.source

    query = if ids == :all, do: query, else: where(query, [l], l.subject_id in ^ids)
    query |> Repo.all() |> Enum.group_by(& &1.subject_id)
  end

  defp kept(release_ids) do
    Repo.all(from k in KeptValue, where: k.release_id in ^release_ids and k.source == "*")
    |> Map.new(&{{&1.release_id, &1.field}, &1})
  end

  defp suggest(_release, nil, _kept), do: []

  defp suggest(release, links, kept) do
    said = Enum.map(links, &{&1.source, theirs(&1)})

    Enum.flat_map(@fields, fn field ->
      ours = ours(release, field)

      # What each source says, less what the files already agree with.
      differing =
        for {source, theirs} <- said,
            value = theirs[field],
            not is_nil(value),
            not Editions.same?(field, ours, value),
            do: {source, value}

      options =
        differing
        |> Enum.group_by(fn {_source, value} -> Editions.comparable(field, value) end)
        |> Enum.map(fn {_key, [{_, value} | _] = held} ->
          %{value: value, sources: Enum.map(held, &elem(&1, 0))}
        end)
        |> Enum.sort_by(&hd(&1.sources))

      with %{} = suggestion <- kind(field, ours, options),
           false <- kept?(kept[{release.id, to_string(field)}], ours, differing) do
        [
          Map.merge(suggestion, %{
            field: field,
            ours: ours,
            options: options,
            signature: signature(differing)
          })
        ]
      else
        _ -> []
      end
    end)
  end

  # Releases holding audio AcoustID identified.
  defp identified_release_ids do
    Repo.all(
      from t in SongOrbit.Catalogue.Track,
        join: f in SongOrbit.Library.AudioFile,
        on: f.track_id == t.id,
        join: p in SongOrbit.AcoustID.Fingerprint,
        on: p.audio_hash == f.audio_hash,
        where: is_nil(f.missing_since) and p.outcome == :identified,
        distinct: true,
        select: t.release_id
    )
  end

  # The recording and AcoustID IDs AcoustID identified for Tracks whose
  # files carry neither, as one gap: `tracks` is `track_id => edits`. A
  # file's own recording ID always stands.
  defp track_ids(release) do
    files =
      Repo.all(
        from f in SongOrbit.Library.AudioFile,
          join: t in SongOrbit.Catalogue.Track,
          on: f.track_id == t.id,
          where: t.release_id == ^release.id and is_nil(f.missing_since)
      )

    identified =
      files
      |> Enum.map(& &1.audio_hash)
      |> Enum.reject(&is_nil/1)
      |> SongOrbit.AcoustID.identified()

    tracks =
      for {track_id, files} <- Enum.group_by(files, & &1.track_id),
          print = Enum.find_value(files, &identified[&1.audio_hash]),
          print != nil,
          tagged = Enum.map(files, &SongOrbit.Catalogue.TagFields.extract(&1.tags || %{})),
          edits =
            Map.reject(
              %{
                recording_mbid:
                  if(Enum.all?(tagged, &is_nil(&1.recording_mbid)), do: print.recording_mbid),
                acoustid_id: if(Enum.all?(tagged, &is_nil(&1.acoustid_id)), do: print.acoustid_id)
              },
              fn {_field, value} -> is_nil(value) end
            ),
          edits != %{},
          into: %{},
          do: {track_id, edits}

    if tracks == %{} do
      []
    else
      [
        %{
          field: @track_ids,
          kind: :gap,
          ours: nil,
          theirs:
            "recording and AcoustID IDs for #{length(Map.keys(tracks))} #{if map_size(tracks) == 1, do: "track", else: "tracks"}",
          sources: ["acoustid"],
          options: [],
          signature: "",
          tracks: tracks
        }
      ]
    end
  end

  defp ours(release, :release_mbid), do: release.musicbrainz_id
  defp ours(%{artist: %{musicbrainz_id: mbid}}, :album_artist_mbid), do: mbid
  defp ours(_release, :album_artist_mbid), do: nil
  defp ours(release, field), do: Map.get(release, field)

  defp theirs(%ExternalLink{source: "discogs"} = link) do
    facts = link.details["facts"] || %{}

    %{
      label: facts["label"],
      catalog_number: facts["catalog_number"],
      barcode: facts["barcode"],
      media: facts["media"],
      country: facts["country"],
      discogs_release_id: link.external_id,
      discogs_master_id: facts["master_id"]
    }
  end

  defp theirs(%ExternalLink{source: "musicbrainz"} = link) do
    facts = link.details["facts"] || %{}

    %{
      label: facts["label"],
      catalog_number: facts["catalog_number"],
      barcode: facts["barcode"],
      media: facts["media"],
      country: facts["country"],
      release_mbid: link.external_id,
      release_group_mbid: facts["release_group_mbid"],
      album_artist_mbid: facts["album_artist_mbid"]
    }
  end

  defp kind(_field, _ours, []), do: nil
  defp kind(_field, _ours, [_, _ | _]), do: %{kind: :conflict, theirs: nil, sources: []}

  defp kind(field, ours, [%{value: value, sources: sources}]) do
    cond do
      is_nil(ours) -> %{kind: :gap, theirs: value, sources: sources}
      field in @ids -> nil
      true -> %{kind: :differs, theirs: value, sources: sources}
    end
  end

  # Every source's differing value, as "Keep mine" remembers them.
  defp signature(differing),
    do: differing |> Enum.sort() |> Enum.map_join("\n", fn {s, v} -> "#{s}=#{v}" end)

  defp kept?(nil, _ours, _differing), do: false
  defp kept?(kept, ours, differing), do: kept.ours == ours and kept.theirs == signature(differing)

  @doc """
  Releases linked releases put in one album (one Discogs Master, one
  MusicBrainz release group) but in different Release Groups, with no
  Editor's choice between them: `%{releases: {a, b}, sources, master,
  release_group}`. Accepting groups them; declining keeps them apart.
  """
  def grouping do
    linked =
      Repo.all(
        from l in ExternalLink,
          join: r in Release,
          on: r.id == l.subject_id,
          where: l.subject_type == "release" and l.status == :linked,
          where:
            (l.source == "discogs" and fragment("?->>'master_id' IS NOT NULL", l.details)) or
              (l.source == "musicbrainz" and
                 fragment("?->'facts'->>'release_group_mbid' IS NOT NULL", l.details)),
          select:
            {l.source,
             fragment(
               "coalesce(?->>'master_id', ?->'facts'->>'release_group_mbid')",
               l.details,
               l.details
             ), r}
      )

    chosen =
      Repo.all(from c in ReleaseGroupChoice, select: {c.release_id, c.other_release_id})
      |> MapSet.new()

    pairs =
      for {{source, album}, members} <-
            Enum.group_by(linked, &{elem(&1, 0), elem(&1, 1)}, &elem(&1, 2)),
          {a, i} <- Enum.with_index(members),
          b <- Enum.drop(members, i + 1),
          a.release_group_id != b.release_group_id,
          {a, b} = if(a.id < b.id, do: {a, b}, else: {b, a}),
          not MapSet.member?(chosen, {a.id, b.id}),
          do: {{a, b}, {source, album}}

    pairs
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.map(fn {releases, albums} ->
      albums = Map.new(albums)

      %{
        releases: releases,
        sources: albums |> Map.keys() |> Enum.sort(),
        master: albums["discogs"],
        release_group: albums["musicbrainz"]
      }
    end)
    |> Enum.sort_by(fn %{releases: {a, b}} -> {a.title, a.id, b.id} end)
  end

  @doc "How many Releases and pairs wait, for Needs attention."
  def attention(%Scope{} = scope) do
    if Authorization.can?(scope, :edit_library) do
      {:ok, waiting} = waiting(scope)
      %{values: waiting, grouping: grouping()}
    else
      %{values: [], grouping: []}
    end
  end

  ## Accepting and keeping

  @doc """
  The edits accepting `wanted` would make: `%{field => value}`, for those
  still suggested. Each wanted is a field, or `{field, source}` to pick a
  source's value for a conflict. For the Release editor's preview.
  """
  def edits(%Release{} = release, wanted) do
    suggestions = Map.new(for_release(release), &{&1.field, &1})

    for want <- wanted,
        {field, source} = if(is_tuple(want), do: want, else: {want, nil}),
        field != @track_ids,
        %{} = suggestion <- [suggestions[field]],
        value = value(suggestion, source),
        not is_nil(value),
        into: %{},
        do: {field, value}
  end

  defp value(%{kind: :conflict, options: options}, source),
    do: Enum.find_value(options, &(source in &1.sources && &1.value))

  defp value(%{theirs: theirs, sources: sources}, source),
    do: if(is_nil(source) or source in sources, do: theirs)

  @doc "The Track edits accepting `wanted` would make: `%{track_id => edits}`."
  def track_edits(%Release{} = release, wanted) do
    if @track_ids in wanted do
      case Enum.find(track_ids(release), &(&1.field == @track_ids)) do
        %{tracks: tracks} -> tracks
        nil -> %{}
      end
    else
      %{}
    end
  end

  @doc """
  Parses what the Release editor is asked to use: `"label"` or
  `"country:musicbrainz"`, comma-separated.
  """
  def parse_wanted(text) do
    for part <- String.split(text || "", ",", trim: true),
        [name | source] = String.split(part, ":", parts: 2),
        field = Enum.find([@track_ids | @fields], &(to_string(&1) == name)),
        field != nil do
      case source do
        [source] when source in @sources -> {field, source}
        _ -> field
      end
    end
  end

  @doc "Keep mine: the Release's value stays, and isn't flagged again while the values stay."
  def keep(%Scope{} = scope, release_id, field) when field in @fields do
    with :ok <- Authorization.authorize(scope, :edit_library),
         %Release{} = release <- Repo.get(Release, release_id),
         %{} = suggestion <- Enum.find(for_release(release), &(&1.field == field)) do
      Repo.insert!(
        %KeptValue{
          release_id: release.id,
          source: "*",
          field: to_string(field),
          ours: suggestion.ours,
          theirs: suggestion.signature,
          user_id: scope.user.id
        },
        on_conflict: {:replace, [:ours, :theirs, :user_id, :updated_at]},
        conflict_target: [:release_id, :source, :field]
      )

      SongOrbit.Discogs.broadcast()
      SongOrbit.MusicBrainz.broadcast()
    else
      nil -> {:error, :not_found}
      error -> error
    end
  end

  @doc "Accepts or declines a grouping suggestion."
  def group(%Scope{} = scope, release_id, other_id, same?) do
    SongOrbit.Catalogue.Grouping.settle(
      scope,
      release_id,
      other_id,
      if(same?, do: :same, else: :apart)
    )
  end
end
