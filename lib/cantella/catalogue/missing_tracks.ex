defmodule Cantella.Catalogue.MissingTracks do
  @moduledoc """
  Whether an album is all there (#209): the tracks its edition lists that
  no present file holds.

  The track list is the linked edition's, the Main source's first. With
  only an album linked it's the shortest one among the album's editions
  Cantella has seen, so a track is only said to be missing when even that
  one has more. With no list to compare against, nothing is said.

  Releases that are parts of one album in the same album folder are
  counted together. A
  disc with nothing held is one line, unless its songs are all held anyway
  (the DVD or SACD copy of a CD). An edition shared by differently titled
  Releases is a box set, and nothing is said.

  An Editor can accept a gap ("This is all I have"); it stays quiet until
  something else goes missing.
  """

  import Ecto.Query

  alias Cantella.{Authorization, Catalogue, ExternalLink, Repo}
  alias Cantella.Accounts.Scope
  alias Cantella.Catalogue.{Recording, Release, Track}
  alias Cantella.Editions.Candidate
  alias Cantella.Library.AudioFile
  alias Cantella.Suggestions.MainSource

  # One file this long, on an album listing more tracks, is the whole disc
  # in one file, not a lone track.
  @whole_disc_ms 15 * 60 * 1000

  @edition_sources ~w(musicbrainz discogs)
  @album_sources ~w(musicbrainz_album discogs_master)
  @pooled [:id, :artist_id, :title, :release_group_id]

  @doc "The Release's missing tracks, `[%{disc, number, title}]`, unless accepted."
  def for_release(release_id), do: all([release_id])[release_id] || []

  @doc """
  What's missing, in words: whole discs are named as discs, not counted as
  tracks. `{what, plural?}`, as in `{"Disc 19 (all 20 tracks)", false}` or
  `{"Disc 19 (all 20 tracks) and 2 tracks", true}`.
  """
  def describe(missing) do
    {discs, tracks} = Enum.split_with(missing, &is_nil(&1.number))

    discs =
      discs
      |> Enum.sort_by(& &1.disc)
      |> Enum.map(fn %{disc: disc, title: title} ->
        case Regex.run(~r/^All (\d+) tracks/, title || "") do
          [_, n] -> "disc #{disc} (all #{n} tracks)"
          _ -> "disc #{disc}"
        end
      end)

    parts =
      discs ++
        case length(tracks) do
          0 -> []
          1 -> ["1 track"]
          n -> ["#{n} tracks"]
        end

    text =
      case parts do
        [one] -> one
        parts -> Enum.join(Enum.drop(parts, -1), ", ") <> " and " <> List.last(parts)
      end

    {String.capitalize(String.first(text)) <> String.slice(text, 1..-1//1),
     length(parts) > 1 or length(tracks) > 1}
  end

  @doc "The IDs of the Releases with tracks missing."
  def release_ids, do: Map.keys(all(:all))

  @doc "Every Release with tracks missing, with what's missing: `%{release_id => [track]}`."
  @spec all_missing() :: %{Ecto.UUID.t() => [map()]}
  def all_missing, do: all(:all)

  @doc "The tracks an Editor has accepted as missing that are still missing."
  def accepted(release_id) do
    case Repo.get(Release, release_id) do
      %Release{accepted_missing: [_ | _] = accepted} ->
        missing = compare([release_id])[release_id] || []
        Enum.filter(missing, &(key(&1) in accepted))

      _ ->
        []
    end
  end

  @doc "\"This is all I have\": accepts what's missing now."
  def accept(%Scope{} = scope, release_id),
    do: set_accepted(scope, release_id, fn -> compare([release_id])[release_id] || [] end)

  @doc "Takes the acceptance back."
  def unaccept(%Scope{} = scope, release_id),
    do: set_accepted(scope, release_id, fn -> [] end)

  defp set_accepted(scope, release_id, tracks) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      Repo.update_all(from(r in Release, where: r.id == ^release_id),
        set: [accepted_missing: Enum.map(tracks.(), &key/1)]
      )

      :ok
    end
  end

  defp key(%{disc: disc, number: number, title: title}), do: "#{disc}.#{number} #{title}"

  # Missing tracks by Release, without those accepted.
  defp all(ids) do
    found = compare(ids)

    accepted =
      Repo.all(
        from r in Release,
          where: r.id in ^Map.keys(found),
          select: {r.id, r.accepted_missing}
      )
      |> Map.new()

    for {id, missing} <- found,
        Enum.any?(missing, &(key(&1) not in Map.get(accepted, id, []))),
        into: %{},
        do: {id, missing}
  end

  # Missing tracks by Release, only for those with some.
  defp compare(ids) do
    # A matched box speaks for its albums (ADR-0016).
    matched = MapSet.new(Cantella.BoxSets.matched_release_ids())

    from_box =
      Cantella.BoxSets.missing_by_release()
      |> Map.filter(fn {id, _} -> ids == :all or id in ids end)

    links = Map.reject(links(ids), fn {id, _} -> MapSet.member?(matched, id) end)
    boxed = boxed(links)
    pools = pools(Map.keys(links) -- boxed)
    held = held(pools |> Map.values() |> List.flatten() |> Enum.uniq())

    # Read once for every Release, not once each.
    main = MainSource.get()
    candidates = candidates(links, main)

    own =
      for {id, release_links} <- links,
          pool = pools[id],
          tracks = Enum.flat_map(pool || [], &Map.get(held, &1, [])),
          Map.has_key?(held, id),
          expected = expected(release_links, main, Map.get(candidates, id, [])),
          missing = missing(expected, tracks),
          missing != [],
          into: %{},
          do: {id, missing}

    Map.merge(own, from_box)
  end

  # Releases linked to an edition that a differently titled Release is linked
  # to as well: discs of a box set, each only part of what's listed.
  defp boxed(links) do
    ids =
      for {_, release_links} <- links,
          l <- release_links,
          l.source in @edition_sources,
          uniq: true,
          do: l.external_id

    Repo.all(
      from l in ExternalLink,
        join: r in Release,
        on: r.id == l.subject_id,
        where:
          l.subject_type == "release" and l.status == :linked and
            l.source in @edition_sources and l.external_id in ^ids,
        select: {l.external_id, r.id, r.title}
    )
    |> Enum.group_by(&elem(&1, 0))
    |> Enum.flat_map(fn {_, shared} ->
      if shared |> Enum.map(&title_key(elem(&1, 2))) |> Enum.uniq() |> length() > 1,
        do: Enum.map(shared, &elem(&1, 1)),
        else: []
    end)
    |> Enum.uniq()
  end

  # Each Release with the others that are part of the same album in the same
  # album folder: its other discs, or pieces of one not yet merged.
  defp pools(ids) do
    mine = Repo.all(from r in Release, where: r.id in ^ids, select: map(r, ^@pooled))
    artists = mine |> Enum.map(& &1.artist_id) |> Enum.uniq()

    others =
      Repo.all(from r in Release, where: r.artist_id in ^artists, select: map(r, ^@pooled))
      |> Enum.map(&Map.put(&1, :key, title_key(&1.title)))

    folders = folders(Enum.map(others, & &1.id))
    by_artist = Enum.group_by(others, & &1.artist_id)

    for release <- mine, into: %{} do
      key = title_key(release.title)

      pool =
        for other <- Map.get(by_artist, release.artist_id, []),
            other.id == release.id or
              (same_release_album?(release, key, other) and
                 share?(folders, release.id, other.id)),
            do: other.id

      {release.id, pool}
    end
  end

  defp same_release_album?(release, key, other) do
    (release.release_group_id != nil and release.release_group_id == other.release_group_id) or
      key == other.key
  end

  defp share?(folders, a, b),
    do: not MapSet.disjoint?(folders[a] || MapSet.new(), folders[b] || MapSet.new())

  # The album folders each Release's files are in: a "CD2" or "Disc 2"
  # folder counts as its parent.
  defp folders(ids) do
    Repo.all(
      from t in Track,
        join: f in AudioFile,
        on: f.track_id == t.id and is_nil(f.missing_since) and is_nil(f.recycled_at),
        where: t.release_id in ^ids,
        select: {t.release_id, f.storage_root_id, f.relative_path}
    )
    |> Enum.group_by(&elem(&1, 0), fn {_, root, path} -> {root, album_folder(path)} end)
    |> Map.new(fn {id, folders} -> {id, MapSet.new(folders)} end)
  end

  defp album_folder(path) do
    folder = Path.dirname(path)

    if Regex.match?(~r/^(cd|dis[ck]) ?\d+\b/i, Path.basename(folder)),
      do: Path.dirname(folder),
      else: folder
  end

  defp links(ids) do
    query =
      from l in ExternalLink,
        join: r in Release,
        on: r.id == l.subject_id,
        where:
          l.subject_type == "release" and l.status == :linked and
            l.source in ^(@edition_sources ++ @album_sources) and is_nil(r.uncatalogued_kind)

    query = if ids == :all, do: query, else: where(query, [l], l.subject_id in ^ids)

    query |> Repo.all() |> Enum.group_by(& &1.subject_id)
  end

  # The Tracks with a present file, by Release.
  defp held(ids) do
    Repo.all(
      from t in Track,
        join: f in AudioFile,
        on: f.track_id == t.id and is_nil(f.missing_since) and is_nil(f.recycled_at),
        left_join: r in Recording,
        on: r.id == t.recording_id,
        where: t.release_id in ^ids,
        distinct: t.id,
        order_by: [t.id, f.relative_path],
        select:
          {t.release_id,
           %{
             disc: t.disc_number,
             number: t.track_number,
             title: t.title,
             recording: r.musicbrainz_id,
             duration_ms: f.duration_ms
           }}
    )
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
  end

  # The candidates seen for the Releases with only an album linked, by
  # Release: the only ones whose track lists are compared.
  defp candidates(links, main) do
    ids = for {id, release_links} <- links, edition(release_links, main) == nil, do: id

    Repo.all(
      from c in Candidate,
        join: s in assoc(c, :search),
        where: s.release_id in ^ids,
        select: {s.release_id, {s.source, c.tracklist, c.album, c.title}}
    )
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
  end

  # The linked edition with a track list, the Main source's first.
  defp edition(links, main) do
    links
    |> Enum.filter(&(&1.source in @edition_sources and tracks_of(&1) != []))
    |> Enum.min_by(&if(&1.source == main, do: 0, else: 1), fn -> nil end)
  end

  defp expected(links, main, candidates) do
    case edition(links, main) do
      nil -> shortest(Enum.filter(links, &(&1.source in @album_sources)), candidates)
      link -> tracks_of(link)
    end
  end

  defp tracks_of(link), do: get_in(link.details, ["facts", "tracks"]) || []

  defp shortest([], _candidates), do: []

  defp shortest(links, candidates) do
    of_album =
      for link <- links,
          {source, tracks, album, title} <- candidates,
          same_album?(link, source, album, title),
          do: tracks

    (Enum.map(links, &tracks_of/1) ++ of_album)
    |> Enum.reject(&(&1 in [nil, []]))
    |> Enum.min_by(&length/1, fn -> [] end)
  end

  defp same_album?(%{source: "musicbrainz_album", external_id: id}, "musicbrainz", album, _),
    do: album["release_group_mbid"] == id

  defp same_album?(%{source: "discogs_master", name: name}, "discogs", _, title),
    do: title_key(title) == title_key(name)

  defp same_album?(_, _, _, _), do: false

  # Each held track accounts for one listed track: by recording, then by
  # title, a nearly identical title, place, and last by title without what's
  # in brackets. A file with no track number that matched nothing could be
  # any of them, so enough of those and nothing is said. A file numbered
  # outside the list is a bonus track and excuses nothing.
  defp missing(expected, held) do
    listed =
      Enum.map(expected, fn t ->
        %{
          disc: t["disc"] || 1,
          number: t["number"],
          title: t["title"],
          recording: t["recording_mbid"]
        }
      end)

    listed = Enum.map(listed, &keyed/1)
    held = Enum.map(renumbered(listed, held), &keyed/1)

    passes = [
      &same_recording?/2,
      &same_title?/2,
      &nearly_same_title?/2,
      &same_place?/2,
      &same_bare_title?/2
    ]

    {unmatched, extra} =
      (Enum.map(passes, &own_disc/1) ++ passes) |> Enum.reduce({listed, held}, &take/2)

    cond do
      whole_disc?(listed, held) -> []
      length(unmatched) <= Enum.count(extra, &is_nil(&1.number)) -> []
      true -> by_disc(listed, unmatched, held)
    end
  end

  # A one-disc list, held as the files' disc 2, is still that disc.
  defp renumbered(listed, held) do
    case {Enum.uniq(Enum.map(listed, & &1.disc)), Enum.uniq(Enum.map(held, &(&1.disc || 1)))} do
      {[disc], [_]} -> Enum.map(held, &%{&1 | disc: disc})
      _ -> held
    end
  end

  defp by_disc(listed, unmatched, held) do
    have = MapSet.new(held, & &1.key)

    unmatched
    |> Enum.reject(&filler?(&1.key))
    |> Enum.group_by(& &1.disc)
    |> Enum.sort()
    |> Enum.flat_map(fn {disc, tracks} ->
      on_disc = Enum.filter(listed, &(&1.disc == disc))
      known = Enum.count(on_disc, &MapSet.member?(have, &1.key))

      cond do
        length(tracks) < length(on_disc) or length(on_disc) < 2 ->
          Enum.map(tracks, &Map.take(&1, [:disc, :number, :title]))

        known >= length(on_disc) * 0.8 ->
          []

        true ->
          [%{disc: disc, number: nil, title: "All #{length(on_disc)} tracks of disc #{disc}"}]
      end
    end)
  end

  defp own_disc(same?),
    do: fn listed, held -> listed.disc == (held.disc || 1) and same?.(listed, held) end

  defp take(same?, {listed, held}) do
    {unmatched, held} =
      Enum.reduce(listed, {[], held}, fn track, {unmatched, held} ->
        case Enum.find_index(held, &same?.(track, &1)) do
          nil -> {[track | unmatched], held}
          at -> {unmatched, List.delete_at(held, at)}
        end
      end)

    {Enum.reverse(unmatched), held}
  end

  defp same_recording?(listed, held),
    do: listed.recording != nil and listed.recording == held.recording

  defp same_title?(listed, held), do: listed.key != "" and listed.key == held.key

  defp nearly_same_title?(listed, held),
    do: String.length(listed.key) > 7 and String.jaro_distance(listed.key, held.key) >= 0.95

  defp same_place?(listed, held),
    do: listed.number == held.number and listed.disc == (held.disc || 1)

  defp same_bare_title?(listed, held),
    do: listed.disc == (held.disc || 1) and listed.bare != "" and listed.bare == held.bare

  # Silence and unnamed hidden tracks aren't worth asking after.
  defp filler?(key), do: key in ["", "untitled", "silence"]

  @doc false
  # A track with its title's keys worked out once, as they're compared many
  # times over.
  def keyed(%{title: title} = track),
    do: Map.merge(track, %{key: title_key(title), bare: bare_key(title)})

  defp bare_key(nil), do: ""
  defp bare_key(title), do: title_key(String.replace(title, ~r/[\(\[].*$/u, ""))

  @doc false
  # Without case, accents or punctuation.
  def title_key(nil), do: ""

  def title_key(title),
    do:
      title
      |> String.normalize(:nfd)
      |> Catalogue.key()
      |> String.replace(~r/[^\p{L}\p{N}]/u, "")

  defp whole_disc?(listed, [%{duration_ms: ms}]),
    do: length(listed) > 1 and is_integer(ms) and ms > @whole_disc_ms

  defp whole_disc?(_, _), do: false
end
