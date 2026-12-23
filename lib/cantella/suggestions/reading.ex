defmodule Cantella.Suggestions.Reading do
  @moduledoc false
  # Compute Suggested values, waiting lists, grouping, and attention.

  import Ecto.Query

  alias Cantella.{Authorization, BoxSets, Casing, Editions, ExternalLink, Repo}
  alias Cantella.Accounts.Scope
  alias Cantella.Catalogue.{LocalCatalogNumbers, Release, ReleaseGroupChoice, TagFields, Track}
  alias Cantella.Library.AudioFile
  alias Cantella.RipLogs.Log
  alias Cantella.Suggestions.{FromFiles, KeptValue, MainSource}
  alias Cantella.Tagging.Locks

  @sources ["discogs", "musicbrainz", "musicbrainz_album", "discogs_master"]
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
    context = context([release.id], links)

    (suggest(Repo.preload(release, :artist), links[release.id], kept, context) ++
       track_id_suggestions(release.id, context))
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
    ids = Enum.uniq(Map.keys(links) ++ unlinked_release_ids())
    kept = kept(ids)
    locks = Locks.for_releases(ids)
    context = context(ids, links)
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
            suggest(&1, links[&1.id], kept, context) ++ track_id_suggestions(&1.id, context),
            locks[&1.id] || no_locks
          ),
        tracks:
          without_locked_tracks(
            suggest_tracks(links[&1.id] || [], kept, files(context, &1.id), context.casing),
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

    main = MainSource.get()

    # Deciding first: the Main source's edition, its album, then the
    # other source's (ADR-0015).
    query
    |> Repo.all()
    |> Enum.group_by(& &1.subject_id)
    |> from_boxes(ids)
    |> Map.new(fn {id, links} ->
      {id,
       links |> without_album_when_edition() |> Enum.sort_by(&MainSource.rank(&1.source, main))}
    end)
  end

  # In a matched box, the box's release gives each album its edition details
  # in place of any edition of its own; the album's own links still describe
  # the album (ADR-0016).
  defp from_boxes(links, ids) do
    query =
      from r in Release,
        join: b in Cantella.BoxSets.BoxSet,
        on: b.id == r.box_set_id,
        where: not is_nil(b.external_id),
        select: {r.id, b}

    query = if ids == :all, do: query, else: where(query, [r], r.id in ^ids)

    boxed = Repo.all(query)
    discs = BoxSets.Discs.tracks(boxed)

    Enum.reduce(boxed, links, fn {id, box}, links ->
      facts = Map.take(box.facts, ~w(label catalog_number barcode media country date))

      # Plus the tracks of whichever of the box's discs are this album's.
      facts =
        case discs[id] do
          nil -> facts
          tracks -> Map.put(facts, "tracks", tracks)
        end

      edition = %ExternalLink{
        source: box.source,
        subject_id: id,
        details: %{"facts" => facts}
      }

      own = Enum.reject(Map.get(links, id, []), &(&1.source in ["discogs", "musicbrainz"]))
      Map.put(links, id, [edition | own])
    end)
  end

  # An album link only stands in for an edition that isn't linked.
  defp without_album_when_edition(links) do
    links
    |> reject_album_for("musicbrainz", "musicbrainz_album")
    |> reject_album_for("discogs", "discogs_master")
  end

  defp reject_album_for(links, edition, album) do
    if Enum.any?(links, &(&1.source == edition)),
      do: Enum.reject(links, &(&1.source == album)),
      else: links
  end

  defp kept(release_ids) do
    Repo.all(from k in KeptValue, where: k.release_id in ^release_ids and k.source == "*")
    |> Map.new(&{{&1.release_id, &1.field}, &1})
  end

  # What's read of Releases' files, all at once so the library-wide list
  # costs the same few queries as one Release's: each present file with its
  # Track and its tags already read into fields, in Track order.
  defp context(release_ids, links) do
    files =
      Repo.all(
        from f in AudioFile,
          join: t in Track,
          on: f.track_id == t.id,
          where: t.release_id in ^release_ids and is_nil(f.missing_since),
          order_by: [t.disc_number, t.track_number, t.position_key, f.relative_path],
          # Only what's read below; a whole row carries the artwork list too.
          select: {t, struct(f, [:id, :track_id, :audio_hash, :relative_path, :tags])}
      )
      |> Enum.map(fn {track, file} ->
        %{
          track: track,
          audio_hash: file.audio_hash,
          path: file.relative_path,
          fields: TagFields.extract(file.tags || %{})
        }
      end)

    %{
      links: links,
      casing: Casing.styler(),
      date_style: Cantella.Suggestions.DateStyle.get(),
      files: Enum.group_by(files, & &1.track.release_id),
      identified:
        files
        |> Enum.map(& &1.audio_hash)
        |> Enum.reject(&is_nil/1)
        |> Cantella.AcoustID.identified(),
      logs:
        Repo.all(
          from l in Log, where: l.release_id in ^release_ids, select: {l.release_id, l.path}
        )
        |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    }
  end

  defp files(context, release_id), do: Map.get(context.files, release_id, [])

  defp suggest(release, links, kept, context) do
    for %{suggestion: %{} = suggestion} <- decide(release, links, kept, context),
        do: suggestion
  end

  @doc """
  Where a Release's sources disagree with each other (ADR-0015): `%{field,
  value, sources, others}`, `value` being what the deciding source holds
  and `others` (`%{value, sources}`) what the rest hold instead. A Locked
  field beats every source, so its `value` is the User's own (as shown),
  `sources` is `:yours`, and `others` is whatever any source says instead.
  For reading only: the deciding source's value is the one suggested.
  """
  def differences(%Release{} = release) do
    links = links([release.id])
    context = context([release.id], links)

    locks = Locks.for_release(release.id).release

    Repo.preload(release, :artist)
    |> decide(links[release.id], %{}, context)
    |> Enum.map(&Map.take(&1, [:field, :value, :sources, :others]))
    |> Enum.map(&yours(&1, locks[&1.field]))
    |> Enum.reject(&(&1.others == []))
  end

  defp yours(entry, nil), do: entry

  defp yours(%{field: field} = entry, lock) do
    others =
      Enum.reject(
        [Map.take(entry, [:value, :sources]) | entry.others],
        &(Cantella.Tagging.shown(field, &1.value) == lock.value)
      )

    %{field: field, value: lock.value, sources: :yours, others: others}
  end

  defp decide(release, links, kept, context) do
    said = Enum.map(links || [], &{&1.source, theirs(&1)})
    files = files(context, release.id)
    file_tags = files |> Enum.take(40) |> Enum.map(& &1.fields)

    local =
      LocalCatalogNumbers.texts(
        Enum.map(files, &{&1.path, &1.fields.comment}),
        Map.get(context.logs, release.id, [])
      )

    Enum.flat_map(@fields, fn field ->
      ours = ours(release, field, file_tags)

      held =
        for {source, theirs} <- said,
            value = context.casing.(field, theirs[field]),
            not is_nil(value),
            do: {source, value}

      style = if field in [:date, :original_date], do: context.date_style, else: "fullest"
      held = held |> with_files_for(style, field, files) |> in_style(style)

      case lead(field, held, &Editions.same?(field, &1, &2), style) do
        nil ->
          []

        %{value: value, sources: sources, others: others} ->
          # What each source says, less what the files already agree with:
          # what "Keep mine" remembers.
          differing =
            for {source, v} <- held,
                not Editions.same?(field, ours, v),
                not (style == "fullest" and vaguer_date?(field, ours, v)),
                do: {source, v}

          suggestion =
            with false <- Editions.same?(field, ours, value),
                 false <- style == "fullest" and vaguer_date?(field, ours, value),
                 false <- style == "fullest" and less_precise?(field, ours, value),
                 false <- contradicts_files?(field, ours, value, local),
                 %{} = suggestion <- kind(field, ours, value, sources),
                 false <- kept?(kept[{release.id, to_string(field)}], ours, differing) do
              Map.merge(suggestion, %{
                field: field,
                ours: ours,
                options: [%{value: value, sources: sources}],
                signature: signature(differing)
              })
            else
              _ -> nil
            end

          [
            %{
              field: field,
              value: value,
              sources: sources,
              others: others,
              suggestion: suggestion
            }
          ]
      end
    end)
  end

  # Under "source" the files' own date only stands in while no source has one.
  defp with_files_for(held, "source", field, _files)
       when held != [] and field in [:date, :original_date],
       do: held

  defp with_files_for(held, _style, field, files), do: with_files(field, held, files)

  defp in_style(held, "year"),
    do:
      Enum.map(held, fn {source, v} ->
        {source, Cantella.Suggestions.DateStyle.apply_to("year", v)}
      end)

  defp in_style(held, _style), do: held

  # The files are one more source for their media. A linked edition saying
  # the same in more detail ("12\" Vinyl") leads; one saying another kind
  # doesn't outrank what the files are.
  defp with_files(:media, held, files) do
    case FromFiles.media(files) do
      nil ->
        held

      media ->
        if Enum.any?(held, fn {_, v} -> Editions.same?(:media, v, media) end),
          do: held ++ [{"files", media}],
          else: [{"files", media} | held]
    end
  end

  # A linked edition's own dates lead.
  defp with_files(field, held, files) when field in [:date, :original_date] do
    value =
      case FromFiles.years(files) do
        nil -> if field == :date, do: FromFiles.tidy_date(files)
        years -> years[field]
      end

    if value, do: held ++ [{"files", value}], else: held
  end

  defp with_files(_field, held, _files), do: held

  @doc false
  # The value that decides a field, from `held` (`{source, value}` in rank
  # order): the first source's, joined by every source that agrees, and for
  # a date the fullest of the agreeing ones ("1990" and "1990-08-28" agree).
  # `others` are the values that disagree, by value.
  def lead(field, held, same?, style \\ "fullest")

  def lead(_field, [], _same?, _style), do: nil

  def lead(field, [{_source, first} | _] = held, same?, style) do
    {agree, disagree} =
      Enum.split_with(held, fn {_source, value} ->
        same?.(first, value) or dates_agree?(field, first, value)
      end)

    value =
      if field in [:date, :original_date] and style == "fullest",
        do: agree |> Enum.map(&elem(&1, 1)) |> Enum.max_by(&String.length(to_string(&1))),
        else: first

    others =
      disagree
      |> Enum.group_by(fn {_source, value} -> Editions.comparable(field, value) end)
      |> Enum.map(fn {_key, [{_, value} | _] = them} ->
        %{value: value, sources: Enum.map(them, &elem(&1, 0))}
      end)
      |> join_dates(field)

    %{value: value, sources: agree |> Enum.map(&elem(&1, 0)) |> Enum.uniq(), others: others}
  end

  defp dates_agree?(field, a, b) when field in [:date, :original_date] do
    {a, b} = {to_string(a), to_string(b)}
    String.starts_with?(a, b) or String.starts_with?(b, a)
  end

  defp dates_agree?(_field, _a, _b), do: false

  # Releases that may have something suggested without a link: audio
  # AcoustID identified, or files that may say something themselves.
  defp unlinked_release_ids do
    Repo.all(
      from t in Cantella.Catalogue.Track,
        join: f in Cantella.Library.AudioFile,
        on: f.track_id == t.id,
        left_join: p in Cantella.AcoustID.Fingerprint,
        on: p.audio_hash == f.audio_hash and p.outcome == :identified,
        where:
          is_nil(f.missing_since) and
            (not is_nil(p.audio_hash) or
               fragment("? ~* ?", f.relative_path, ^FromFiles.path_pattern()) or
               fragment("?::text ~* ?", f.tags, ^FromFiles.tags_pattern())),
        distinct: true,
        select: t.release_id
    )
  end

  # Track identity IDs the files lack: AcoustID's recording and AcoustID
  # IDs, and MusicBrainz's recording, release-track and artist IDs from
  # the linked edition. One gap: `tracks` is `track_id => edits`. A file's
  # own IDs always stand.
  @doc false
  def track_ids(release),
    do: track_id_suggestions(release.id, context([release.id], links([release.id])))

  defp track_id_suggestions(release_id, context) do
    files = files(context, release_id)
    identified = context.identified
    mb_by_track = mb_track_ids(context.links[release_id] || [], files)

    tracks =
      for {track_id, track_files} <- Enum.group_by(files, & &1.track.id),
          tagged = Enum.map(track_files, & &1.fields),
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

  # MusicBrainz facts for a Release's Tracks, matched by disc and number.
  defp mb_track_ids(links, files) do
    theirs =
      case Enum.find(links, &(&1.source == "musicbrainz")) do
        nil -> []
        link -> link.details["facts"]["tracks"] || []
      end

    if theirs == [] do
      %{}
    else
      files |> Enum.group_by(& &1.track.id) |> Enum.map(&placed/1) |> match(theirs)
    end
  end

  defp placed({track_id, [%{fields: fields, path: path} | _]}),
    do: %{
      track: %{id: track_id},
      title: fields.title,
      track_number: fields.track_number,
      disc: fields.disc_number,
      path: path
    }

  defp any_acoustid?(tracks, identified, files) do
    Enum.any?(tracks, fn {track_id, edits} ->
      Map.has_key?(edits, :acoustid_id) or
        (Map.has_key?(edits, :recording_mbid) and
           Enum.any?(files, &(&1.track.id == track_id and identified[&1.audio_hash])))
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
    context = context([release.id], %{})

    links
    |> suggest_tracks(kept, files(context, release.id), context.casing)
    |> without_locked_tracks(Locks.for_release(release.id))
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

  defp suggest_tracks([], _kept, _files, _casing), do: []

  defp suggest_tracks(links, kept, files, casing) do
    ours = our_tracks(files)

    said =
      for link <- links,
          tracks = link.details["facts"]["tracks"] || [],
          tracks != [],
          do: {link.source, match(ours, tracks)}

    for %{track: track} = our <- ours,
        changes = track_changes(our, said, kept, casing),
        changes != [],
        do: %{track: track, changes: changes}
  end

  # The Release's Tracks with what their files say: `%{track, title,
  # artist, artist_sort, composer, discsubtitle, isrc, track_number,
  # disc}`, from the first present file.
  defp our_tracks(files) do
    files
    |> Enum.uniq_by(& &1.track.id)
    |> Enum.map(fn %{track: track, fields: fields, path: path} ->
      %{
        track: track,
        title: fields.title,
        artist: fields.artist,
        artist_sort: fields.artist_sort,
        composer: fields.composer,
        discsubtitle: fields.discsubtitle,
        isrc: fields.isrc,
        track_number: fields.track_number,
        disc: fields.disc_number,
        path: path
      }
    end)
  end

  # track id => what a source lists for it: at its place by track number.
  # A Track without one is matched by its title, or else by the number its
  # file name starts with; never by where it sorts, which without numbers
  # says nothing of the order on the disc.
  defp match(ours, theirs) do
    by_place = Map.new(theirs, &{{&1["disc"], &1["number"]}, &1})
    by_title = unique_by(theirs, &title_key(&1["title"]))
    numbered = unique_by(Enum.filter(ours, &is_nil(&1.track_number)), &file_place/1)

    for our <- ours,
        found =
          if(our.track_number,
            do: by_place[{our.disc, our.track_number}],
            else:
              by_title[title_key(our.title)] ||
                (numbered[file_place(our)] && by_place[file_place(our)])
          ),
        into: %{},
        do: {our.track.id, found}
  end

  # Those whose key no other shares, by it.
  defp unique_by(items, key) do
    for {value, [item]} <- Enum.group_by(items, key), value not in [nil, ""], into: %{} do
      {value, item}
    end
  end

  defp title_key(title), do: Cantella.Discogs.name_key(title)

  # The disc and the number "04-title.mp3" or "04 Title.flac" starts with.
  defp file_place(%{disc: disc, path: path}) do
    case Regex.run(~r/^(\d{1,2})[\s._-]+(?=\D)/, Path.basename(path)) do
      [_, number] -> {disc, String.to_integer(number)}
      nil -> nil
    end
  end

  defp track_changes(our, said, kept, casing) do
    Enum.flat_map(@track_fields, fn field ->
      ours = if field == :track, do: our.track_number, else: Map.get(our, field)
      key = "track:#{our.track.id}:#{field}"

      held =
        for {source, matched} <- said,
            theirs = matched[our.track.id],
            value = their_track_value(theirs, field, casing),
            not is_nil(value),
            do: {source, value}

      same? = &Editions.same?(field, &1 && to_string(&1), to_string(&2))

      differing =
        for {source, value} <- held, not same?.(ours, value), do: {source, value}

      # The first-ranked source that lists it decides (ADR-0015).
      kind =
        case lead(field, held, &(String.trim(to_string(&1)) == String.trim(to_string(&2)))) do
          nil -> nil
          %{value: v, sources: s} -> track_kind(field, ours, v, s, same?)
        end

      options = if kind, do: [%{value: kind.theirs, sources: kind.sources}], else: []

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

  # "Track 3" or "02 Unknown Title" is a ripper saying it didn't know.
  @no_title ~r/^\s*(\d+[\s._-]*)?(track\s*\d+|unknown title|untitled)\s*$/i

  defp track_kind(field, ours, value, sources, same?) do
    cond do
      same?.(ours, value) -> nil
      is_nil(ours) -> %{kind: :gap, theirs: value, sources: sources}
      field == :title and ours =~ @no_title -> %{kind: :gap, theirs: value, sources: sources}
      field == :track -> nil
      true -> %{kind: :differs, theirs: value, sources: sources}
    end
  end

  defp their_track_value(theirs, :track, _casing), do: theirs["number"]
  defp their_track_value(theirs, :disc, _casing), do: theirs["disc"]
  defp their_track_value(theirs, field, casing), do: casing.(field, theirs[to_string(field)])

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

  # A Discogs Master: the album as Discogs groups its editions.
  defp theirs(%ExternalLink{source: "discogs_master"} = link) do
    facts = link.details["facts"] || %{}

    %{
      album: facts["album"],
      album_artist: facts["album_artist"],
      original_date: facts["original_date"],
      genre: facts["genre"],
      discogs_master_id: link.external_id
    }
  end

  # An album link: only what's true of the album, never an edition's label,
  # catalogue number, barcode, country or media.
  defp theirs(%ExternalLink{source: "musicbrainz_album"} = link) do
    facts = link.details["facts"] || %{}

    %{
      album: facts["album"],
      album_artist: facts["album_artist"],
      album_artist_sort: facts["album_artist_sort"],
      original_date: facts["original_date"],
      release_type: facts["release_type"],
      compilation: facts["compilation"],
      release_group_mbid: facts["release_group_mbid"],
      album_artist_mbid: facts["album_artist_mbid"]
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

  # A date the files hold in full ("2010-01-18") is never swapped for a
  # vaguer one ("2010", "2010-01") that it starts with.
  @doc false
  def vaguer_date?(field, ours, theirs)
      when field in [:date, :original_date] and is_binary(ours) and is_binary(theirs),
      do: ours != theirs and String.starts_with?(ours, theirs)

  def vaguer_date?(_field, _ours, _theirs), do: false

  # Sources that give the same date to different precision ("1990" and
  # "1990-08-28") agree: they're one option, with the fuller date.
  @doc false
  def join_dates(options, field) when field in [:date, :original_date] do
    options
    |> Enum.sort_by(&(-String.length(to_string(&1.value))))
    |> Enum.reduce([], fn option, kept ->
      case Enum.find_index(
             kept,
             &String.starts_with?(to_string(&1.value), to_string(option.value))
           ) do
        nil ->
          kept ++ [option]

        i ->
          List.update_at(kept, i, &%{&1 | sources: Enum.uniq(&1.sources ++ option.sources)})
      end
    end)
    |> Enum.sort_by(&hd(&1.sources))
  end

  def join_dates(options, _field), do: options

  # A source never replaces a catalogue number the files also give in their
  # names or comments with one they don't mention.
  defp contradicts_files?(:catalog_number, ours, theirs, local),
    do:
      LocalCatalogNumbers.mentions?(local, ours) and
        not LocalCatalogNumbers.mentions?(local, theirs)

  defp contradicts_files?(_field, _ours, _theirs, _local), do: false

  # A date never loses its month or day to a source that disagrees.
  defp less_precise?(field, ours, value)
       when field in [:date, :original_date] and not is_nil(ours),
       do: FromFiles.precision(value) < FromFiles.precision(ours)

  defp less_precise?(_field, _ours, _value), do: false

  defp kind(field, ours, value, sources) do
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
