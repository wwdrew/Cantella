defmodule Cantella.Suggestions.Reading do
  @moduledoc false
  # Compute Suggested values, waiting lists, grouping, and attention.

  import Ecto.Query

  alias Cantella.{Authorization, Casing, Editions, ExternalLink, Repo}
  alias Cantella.Accounts.Scope
  alias Cantella.Catalogue.{Release, ReleaseGroupChoice, TagFields, Track}
  alias Cantella.Library.AudioFile
  alias Cantella.Suggestions.KeptValue
  alias Cantella.Tagging.Locks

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
  @ids [
    :discogs_release_id,
    :discogs_master_id,
    :release_mbid,
    :release_group_mbid,
    :album_artist_mbid
  ]
  @track_fields [:title, :artist, :artist_sort, :composer, :discsubtitle, :isrc, :track, :disc]

  @doc false
  def track_fields, do: @track_fields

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
    with :ok <- Authorization.authorize(scope, :edit_library), do: {:ok, waiting_all()}
  end

  @doc false
  # Waiting Releases without an authorization check — for Policies' scheduled
  # propose pass, which never writes by itself.
  def waiting_all do
    links = links(:all)
    ids = Enum.uniq(Map.keys(links) ++ identified_release_ids())
    kept = kept(ids)
    locks = Locks.for_releases(ids)
    no_locks = %{release: %{}, tracks: %{}}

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
    |> Enum.reject(&(&1.suggestions == [] and &1.tracks == []))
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
    # Read the files' tags once, not once per field.
    file_tags = file_tags(release.id)

    Enum.flat_map(@fields, fn field ->
      ours = ours(release, field, file_tags)

      # What each source says, less what the files already agree with.
      differing =
        for {source, theirs} <- said,
            value = Casing.apply(field, theirs[field]),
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

  # Track identity IDs the files lack: AcoustID's recording and AcoustID
  # IDs, and MusicBrainz's recording, release-track and artist IDs from
  # the linked edition. One gap: `tracks` is `track_id => edits`. A file's
  # own IDs always stand.
  @doc false
  def track_ids(release) do
    files =
      Repo.all(
        from f in Cantella.Library.AudioFile,
          join: t in Cantella.Catalogue.Track,
          on: f.track_id == t.id,
          where: t.release_id == ^release.id and is_nil(f.missing_since),
          # Only what's read below; a whole row carries the artwork list too.
          select: struct(f, [:id, :track_id, :audio_hash, :tags])
      )

    identified =
      files
      |> Enum.map(& &1.audio_hash)
      |> Enum.reject(&is_nil/1)
      |> Cantella.AcoustID.identified()

    mb_by_track = mb_track_ids(release, files)

    tracks =
      for {track_id, track_files} <- Enum.group_by(files, & &1.track_id),
          tagged = Enum.map(track_files, &Cantella.Catalogue.TagFields.extract(&1.tags || %{})),
          edits =
            Map.merge(
              mb_id_edits(mb_by_track[track_id], tagged),
              acoustid_id_edits(
                Enum.find_value(track_files, &identified[&1.audio_hash]),
                tagged
              )
            ),
          edits != %{},
          into: %{},
          do: {track_id, edits}

    if tracks == %{} do
      []
    else
      sources =
        []
        |> then(fn s ->
          if any_acoustid?(tracks, identified, files), do: s ++ ["acoustid"], else: s
        end)
        |> then(fn s -> if any_mb?(tracks, mb_by_track), do: s ++ ["musicbrainz"], else: s end)

      n = map_size(tracks)

      [
        %{
          field: @track_ids,
          kind: :gap,
          ours: nil,
          theirs: "IDs for #{n} #{if n == 1, do: "track", else: "tracks"}",
          sources: sources,
          options: [],
          signature: "",
          tracks: tracks
        }
      ]
    end
  end

  defp acoustid_id_edits(nil, _tagged), do: %{}

  defp acoustid_id_edits(print, tagged) do
    Map.reject(
      %{
        recording_mbid:
          if(Enum.all?(tagged, &is_nil(&1.recording_mbid)), do: print.recording_mbid),
        acoustid_id: if(Enum.all?(tagged, &is_nil(&1.acoustid_id)), do: print.acoustid_id)
      },
      fn {_field, value} -> is_nil(value) end
    )
  end

  defp mb_id_edits(nil, _tagged), do: %{}

  defp mb_id_edits(theirs, tagged) do
    Map.reject(
      %{
        recording_mbid:
          if(Enum.all?(tagged, &is_nil(&1.recording_mbid)), do: theirs["recording_mbid"]),
        release_track_mbid:
          if(Enum.all?(tagged, &is_nil(&1.release_track_mbid)),
            do: theirs["release_track_mbid"]
          ),
        artist_mbid: if(Enum.all?(tagged, &is_nil(&1.artist_mbid)), do: theirs["artist_mbid"])
      },
      fn {_field, value} -> is_nil(value) end
    )
  end

  # MusicBrainz facts for this Release's Tracks, matched by disc and number.
  defp mb_track_ids(release, files) do
    case Enum.find(links([release.id])[release.id] || [], &(&1.source == "musicbrainz")) do
      nil ->
        %{}

      link ->
        theirs = link.details["facts"]["tracks"] || []

        if theirs == [] do
          %{}
        else
          ours =
            files
            |> Enum.group_by(& &1.track_id)
            |> Enum.map(fn {track_id, track_files} ->
              file = hd(track_files)
              fields = Cantella.Catalogue.TagFields.extract(file.tags || %{})

              %{
                track: %{id: track_id},
                track_number: fields.track_number,
                disc: fields.disc_number
              }
            end)

          match(ours, theirs)
        end
    end
  end

  defp any_acoustid?(tracks, identified, files) do
    Enum.any?(tracks, fn {track_id, edits} ->
      Map.has_key?(edits, :acoustid_id) or
        (Map.has_key?(edits, :recording_mbid) and
           Enum.any?(files, &(&1.track_id == track_id and identified[&1.audio_hash])))
    end)
  end

  defp any_mb?(tracks, mb_by_track) do
    Enum.any?(tracks, fn {track_id, edits} ->
      mb = mb_by_track[track_id] || %{}

      Map.has_key?(edits, :release_track_mbid) or Map.has_key?(edits, :artist_mbid) or
        (Map.has_key?(edits, :recording_mbid) and is_binary(mb["recording_mbid"]))
    end)
  end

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
  # artist, artist_sort, composer, discsubtitle, isrc, track_number,
  # disc}`, from the first present file.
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
        artist_sort: fields.artist_sort,
        composer: fields.composer,
        discsubtitle: fields.discsubtitle,
        isrc: fields.isrc,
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
  defp their_track_value(theirs, :disc), do: theirs["disc"]

  defp their_track_value(theirs, field),
    do: Casing.apply(field, theirs[to_string(field)])

  # These live only in file tags, not on the Release row.
  @file_fields [
    :genre,
    :compilation,
    :original_date,
    :release_type,
    :release_status,
    :language,
    :script
  ]

  defp ours(release, :album, _tags), do: release.title
  defp ours(%{artist: %{name: name}}, :album_artist, _tags), do: name
  defp ours(_release, :album_artist, _tags), do: nil
  defp ours(%{artist: %{sort_name: sort}}, :album_artist_sort, _tags), do: sort
  defp ours(_release, :album_artist_sort, _tags), do: nil
  defp ours(release, :release_mbid, _tags), do: release.musicbrainz_id
  defp ours(%{artist: %{musicbrainz_id: mbid}}, :album_artist_mbid, _tags), do: mbid
  defp ours(_release, :album_artist_mbid, _tags), do: nil
  defp ours(_release, field, tags) when field in @file_fields, do: file_field(tags, field)
  defp ours(release, field, _tags), do: Map.get(release, field)

  # The tags of a Release's present files, each read into its fields once.
  defp file_tags(release_id) do
    Repo.all(
      from f in AudioFile,
        join: t in Track,
        on: f.track_id == t.id,
        where: t.release_id == ^release_id and is_nil(f.missing_since),
        select: f.tags,
        limit: 40
    )
    |> Enum.map(&TagFields.extract(&1 || %{}))
  end

  defp file_field(tags, field) do
    tags
    |> Enum.map(&Map.get(&1, field))
    |> Enum.uniq()
    |> case do
      [value] -> blank_file_value(field, value)
      _ -> nil
    end
  end

  defp blank_file_value(:genre, []), do: nil
  # Missing COMPILATION means not a compilation; TagFields reads that as false.
  defp blank_file_value(:compilation, false), do: nil
  defp blank_file_value(_field, value), do: value

  defp theirs(%ExternalLink{source: "discogs"} = link) do
    facts = link.details["facts"] || %{}

    %{
      album: facts["album"],
      album_artist: facts["album_artist"],
      album_artist_sort: facts["album_artist_sort"],
      date: facts["date"],
      genre: facts["genre"],
      compilation: facts["compilation"],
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
      album_artist_sort: facts["album_artist_sort"],
      date: facts["date"],
      original_date: facts["original_date"],
      release_type: facts["release_type"],
      release_status: facts["release_status"],
      language: facts["language"],
      script: facts["script"],
      compilation: facts["compilation"],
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
      field in [:date, :original_date] and is_binary(ours) and String.starts_with?(value, ours) ->
        %{kind: :gap, theirs: value, sources: sources}

      true ->
        %{kind: :differs, theirs: value, sources: sources}
    end
  end

  # Every source's differing value, as "Keep mine" remembers them.
  defp signature(differing),
    do:
      differing
      |> Enum.sort()
      |> Enum.map_join("\n", fn {s, v} -> "#{s}=#{sig_value(v)}" end)

  defp sig_value(v) when is_list(v), do: Enum.join(v, ";")
  defp sig_value(v), do: to_string(v)

  defp kept?(nil, _ours, _differing), do: false

  defp kept?(kept, ours, differing),
    do: kept.ours == kept_ours(ours) and kept.theirs == signature(differing)

  defp kept_ours(nil), do: nil
  defp kept_ours(ours), do: sig_value(ours)

  @doc """
  Releases linked releases put in one album (one Discogs Master, one
  MusicBrainz release group) but in different Release Groups, with no
  Editor's choice between them: `%{releases: {a, b}, sources, master,
  release_group}`. Accepting groups them; declining keeps them apart.

  `release_id:` keeps only the pairs with that Release, reading only the
  albums it's linked to rather than the whole library.
  """
  def grouping(opts \\ []) do
    release_id = Keyword.get(opts, :release_id)
    linked = linked_albums(release_id)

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
    |> Enum.filter(fn %{releases: {a, b}} -> is_nil(release_id) or release_id in [a.id, b.id] end)
    |> Enum.sort_by(fn %{releases: {a, b}} -> {a.title, a.id, b.id} end)
  end

  @album_id "coalesce(?->>'master_id', ?->'facts'->>'release_group_mbid')"

  # `{source, album id, release}` for each Release linked to a Discogs
  # Master or a MusicBrainz release group; for one Release, only its albums.
  defp linked_albums(nil), do: Repo.all(linked_albums_query())

  defp linked_albums(release_id) do
    ours =
      linked_albums_query()
      |> where([l], l.subject_id == ^release_id)
      |> Repo.all()
      |> MapSet.new(fn {source, album, _release} -> {source, album} end)

    if MapSet.size(ours) == 0 do
      []
    else
      albums = Enum.map(ours, &elem(&1, 1))

      linked_albums_query()
      |> where([l], fragment(@album_id, l.details, l.details) in ^albums)
      |> Repo.all()
      |> Enum.filter(fn {source, album, _release} -> MapSet.member?(ours, {source, album}) end)
    end
  end

  defp linked_albums_query do
    from l in ExternalLink,
      join: r in Release,
      on: r.id == l.subject_id,
      where: l.subject_type == "release" and l.status == :linked,
      where:
        (l.source == "discogs" and fragment("?->>'master_id' IS NOT NULL", l.details)) or
          (l.source == "musicbrainz" and
             fragment("?->'facts'->>'release_group_mbid' IS NOT NULL", l.details)),
      select: {l.source, fragment(@album_id, l.details, l.details), r}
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
end
