defmodule Cantella.Suggestions do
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

  alias Cantella.{Authorization, Editions, ExternalLink, Repo}
  alias Cantella.Accounts.Scope
  alias Cantella.Catalogue.{Release, ReleaseGroupChoice}
  alias Cantella.Suggestions.KeptValue
  alias Cantella.Tagging.Locks

  @sources ["discogs", "musicbrainz"]
  # Every Track's MusicBrainz recording and AcoustID IDs, as one suggestion.
  @track_ids :track_ids
  @fields [
    :album,
    :album_artist,
    :date,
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

    (suggest(Repo.preload(release, :artist), links[release.id], kept) ++ track_ids(release))
    |> without_locked(Locks.for_release(release.id))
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
      locks = Locks.for_releases(ids)
      no_locks = %{release: %{}, tracks: %{}}

      {:ok,
       Repo.all(
         from r in Release,
           where: r.id in ^ids,
           order_by: r.title,
           preload: :artist
       )
       |> Enum.map(
         &%{
           release: &1,
           suggestions:
             without_locked(
               suggest(&1, links[&1.id], kept) ++ track_ids(&1),
               locks[&1.id] || no_locks
             ),
           tracks:
             without_locked_tracks(
               suggest_tracks(&1, links[&1.id] || [], kept),
               locks[&1.id] || no_locks
             )
         }
       )
       |> Enum.reject(&(&1.suggestions == [] and &1.tracks == []))}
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
      from t in Cantella.Catalogue.Track,
        join: f in Cantella.Library.AudioFile,
        on: f.track_id == t.id,
        join: p in Cantella.AcoustID.Fingerprint,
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
        from f in Cantella.Library.AudioFile,
          join: t in Cantella.Catalogue.Track,
          on: f.track_id == t.id,
          where: t.release_id == ^release.id and is_nil(f.missing_since)
      )

    identified =
      files
      |> Enum.map(& &1.audio_hash)
      |> Enum.reject(&is_nil/1)
      |> Cantella.AcoustID.identified()

    tracks =
      for {track_id, files} <- Enum.group_by(files, & &1.track_id),
          print = Enum.find_value(files, &identified[&1.audio_hash]),
          print != nil,
          tagged = Enum.map(files, &Cantella.Catalogue.TagFields.extract(&1.tags || %{})),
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

  @track_fields [:title, :artist, :track]

  @doc """
  What linked sources say differently of a Release's Tracks, matched by
  disc and number (or, where the files number none, by order): each
  Track's `changes`, shaped like Suggested values with `key`
  `"track:<id>:<field>"`. Track numbers are only ever filled in.
  """
  def tracks_for_release(%Release{} = release) do
    links = links([release.id])[release.id] || []
    kept = kept([release.id])
    release |> suggest_tracks(links, kept) |> without_locked_tracks(Locks.for_release(release.id))
  end

  # A locked field (#150) is never suggested.
  defp without_locked(suggestions, locks) do
    Enum.flat_map(suggestions, fn
      %{field: @track_ids, tracks: tracks} = suggestion ->
        tracks =
          tracks
          |> Map.new(fn {id, edits} ->
            {id, Map.drop(edits, Map.keys(locks.tracks[id] || %{}))}
          end)
          |> Map.reject(fn {_id, edits} -> edits == %{} end)

        if tracks == %{}, do: [], else: [%{suggestion | tracks: tracks}]

      %{field: field} = suggestion ->
        if Map.has_key?(locks.release, field), do: [], else: [suggestion]
    end)
  end

  defp without_locked_tracks(tracks, locks) do
    for %{track: track, changes: changes} <- tracks,
        locked = locks.tracks[track.id] || %{},
        changes = Enum.reject(changes, &Map.has_key?(locked, &1.field)),
        changes != [],
        do: %{track: track, changes: changes}
  end

  defp suggest_tracks(_release, [], _kept), do: []

  defp suggest_tracks(release, links, kept) do
    ours = our_tracks(release)

    said =
      for link <- links,
          tracks = link.details["facts"]["tracks"] || [],
          tracks != [],
          do: {link.source, match(ours, tracks)}

    for %{track: track} = our <- ours,
        changes = track_changes(our, said, kept),
        changes != [],
        do: %{track: track, changes: changes}
  end

  # The Release's Tracks with what their files say: `%{track, title,
  # artist, track_number, disc}`, from the first present file.
  defp our_tracks(release) do
    Repo.all(
      from t in Cantella.Catalogue.Track,
        join: f in Cantella.Library.AudioFile,
        on: f.track_id == t.id,
        where: t.release_id == ^release.id and is_nil(f.missing_since),
        order_by: [t.disc_number, t.track_number, t.position_key, f.relative_path],
        select: {t, f.tags}
    )
    |> Enum.uniq_by(fn {t, _tags} -> t.id end)
    |> Enum.map(fn {track, tags} ->
      fields = Cantella.Catalogue.TagFields.extract(tags || %{})

      %{
        track: track,
        title: fields.title,
        artist: fields.artist,
        track_number: fields.track_number,
        disc: fields.disc_number
      }
    end)
  end

  # track id => what a source lists at that place.
  defp match(ours, theirs) do
    by_place = Map.new(theirs, &{{&1["disc"], &1["number"]}, &1})
    in_order = length(ours) == length(theirs)

    ours
    |> Enum.with_index()
    |> Enum.flat_map(fn {our, i} ->
      case {our.track_number, in_order} do
        {nil, true} -> [{our.track.id, Enum.at(theirs, i)}]
        {nil, false} -> []
        {n, _} -> if t = by_place[{our.disc, n}], do: [{our.track.id, t}], else: []
      end
    end)
    |> Map.new()
  end

  defp track_changes(our, said, kept) do
    Enum.flat_map(@track_fields, fn field ->
      ours = if field == :track, do: our.track_number, else: Map.get(our, field)
      key = "track:#{our.track.id}:#{field}"

      differing =
        for {source, matched} <- said,
            theirs = matched[our.track.id],
            value = their_track_value(theirs, field),
            not is_nil(value),
            not Editions.same?(field, ours && to_string(ours), to_string(value)),
            do: {source, value}

      options =
        differing
        |> Enum.group_by(fn {_source, value} -> value |> to_string() |> String.trim() end)
        |> Enum.map(fn {_key, [{_, value} | _] = held} ->
          %{value: value, sources: Enum.map(held, &elem(&1, 0))}
        end)
        |> Enum.sort_by(&hd(&1.sources))

      kind =
        case options do
          [] -> nil
          [_, _ | _] -> %{kind: :conflict, theirs: nil, sources: []}
          [%{value: v, sources: s}] when is_nil(ours) -> %{kind: :gap, theirs: v, sources: s}
          _ when field == :track -> nil
          [%{value: v, sources: s}] -> %{kind: :differs, theirs: v, sources: s}
        end

      with %{} = suggestion <- kind,
           false <- kept?(kept[{our.track.release_id, key}], ours && to_string(ours), differing) do
        [
          Map.merge(suggestion, %{
            field: field,
            key: key,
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

  defp their_track_value(theirs, :track), do: theirs["number"]
  defp their_track_value(theirs, field), do: theirs[to_string(field)]

  defp ours(release, :album), do: release.title
  defp ours(%{artist: %{name: name}}, :album_artist), do: name
  defp ours(_release, :album_artist), do: nil
  defp ours(release, :release_mbid), do: release.musicbrainz_id
  defp ours(%{artist: %{musicbrainz_id: mbid}}, :album_artist_mbid), do: mbid
  defp ours(_release, :album_artist_mbid), do: nil
  defp ours(release, field), do: Map.get(release, field)

  defp theirs(%ExternalLink{source: "discogs"} = link) do
    facts = link.details["facts"] || %{}

    %{
      album: facts["album"],
      album_artist: facts["album_artist"],
      date: facts["date"],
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
      album: facts["album"],
      album_artist: facts["album_artist"],
      date: facts["date"],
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
      is_nil(ours) ->
        %{kind: :gap, theirs: value, sources: sources}

      field in @ids ->
        nil

      # A fuller date than the files' ("2010-01-18" for "2010") fills a gap.
      field == :date and String.starts_with?(value, ours) ->
        %{kind: :gap, theirs: value, sources: sources}

      true ->
        %{kind: :differs, theirs: value, sources: sources}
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

  ## Filling empty fields (#150)

  @doc """
  What "Fill empty fields where sources agree" would fill: for each
  Release, its gaps, the fields its files leave empty that no two sources
  disagree about, with the value and the sources holding it. Values the
  files already hold, and conflicts, are left for one at a time.
  `%{release, gaps}`, by title. Editors only.
  """
  def fillable(%Scope{} = scope) do
    with {:ok, waiting} <- waiting(scope), do: {:ok, gaps(waiting)}
  end

  @doc "The gaps among `waiting/1`'s Releases, as `fillable/1` gives them."
  def gaps(waiting) do
    for %{release: release, suggestions: suggestions} <- waiting,
        gaps = Enum.filter(suggestions, &(&1.kind == :gap)),
        gaps != [],
        do: %{release: release, gaps: gaps}
  end

  @doc """
  Fills the chosen gaps, `%{release_id => [field]}`: one Tag Change per
  Release, by the Editor, through the usual plan, noting the sources each
  value came from. Gaps no longer waiting are skipped. Returns how many
  Releases were changed.
  """
  def fill(%Scope{} = scope, wanted) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      changed =
        for {release_id, fields} <- wanted,
            {:ok, %{release: release}} <- [Cantella.Tagging.editor(scope, release_id)],
            gaps = Map.new(for(%{kind: :gap} = s <- for_release(release), do: {s.field, s})),
            fields = Enum.filter(fields, &Map.has_key?(gaps, &1)),
            fields != [],
            edits = edits(release, fields),
            tracks = track_edits(release, fields),
            {:ok, plan} = Cantella.Tagging.plan(scope, release, %{release: edits, tracks: tracks}),
            plan.files != [] or plan.unwritable != [] do
          accepted = Map.new(fields, &{to_string(&1), gaps[&1].sources})

          {:ok, _change} =
            Cantella.Tagging.create_change(scope, release, plan,
              details: %{"accepted" => accepted}
            )

          release.id
        end

      {:ok, length(changed)}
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
    suggestions = Map.new(for_release(release), &{&1.field, &1})

    track_changes =
      if Enum.any?(wanted, &match?({:track, _, _}, &1)) or
           Enum.any?(wanted, &match?({:track, _, _, _}, &1)),
         do:
           release
           |> tracks_for_release()
           |> Enum.flat_map(& &1.changes)
           |> Map.new(&{&1.key, &1}),
         else: %{}

    Enum.reduce(wanted, %{}, fn want, acc ->
      case with_source(want) do
        @track_ids ->
          if suggestions[@track_ids],
            do:
              Map.merge(acc, %{"recording_mbid" => ["acoustid"], "acoustid_id" => ["acoustid"]}),
            else: acc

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
        case Enum.find(track_ids(release), &(&1.field == @track_ids)) do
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
          for %{track: track, changes: changes} <- tracks_for_release(release),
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
           |> tracks_for_release()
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
         %{} = suggestion <- Enum.find(for_release(release), &(&1.field == field)) do
      kept!(scope, release.id, to_string(field), suggestion.ours, suggestion.signature)
    else
      nil -> {:error, :not_found}
      error -> error
    end
  end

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
