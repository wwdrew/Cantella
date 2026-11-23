defmodule Cantella.Catalogue.Browse do
  @moduledoc """
  Reading the catalogue: browsing, search, and release/artist pages.

  Cataloguing (placing files into Artists, Releases, Tracks and Recordings)
  stays in `Cantella.Catalogue`. Callers can use this module directly or the
  matching functions on `Cantella.Catalogue`, which delegate here.
  """

  import Ecto.Query

  alias Cantella.{Authorization, Repo}
  alias Cantella.Accounts.Scope

  alias Cantella.Catalogue.{Artist, Release, ReleaseGroup, Track}

  alias Cantella.Library.{AudioFile, FileType}

  @doc "How much the catalogue holds."
  def stats(%Scope{} = scope) do
    with :ok <- Authorization.authorize(scope, :view_library) do
      {:ok,
       %{
         tracks: Repo.aggregate(Track, :count),
         releases: Repo.aggregate(Release, :count),
         artists: Repo.aggregate(listed_artists(), :count)
       }}
    end
  end

  @doc "A page of Releases, by album artist then year."
  def list_releases(%Scope{} = scope, opts \\ []) do
    with :ok <- Authorization.authorize(scope, :view_library) do
      query =
        from r in Release,
          left_join: a in assoc(r, :artist),
          order_by: [
            fragment("lower(coalesce(?, ?, ''))", a.sort_name, a.name),
            r.year,
            r.title
          ],
          preload: [artist: a]

      query =
        case Keyword.fetch(opts, :ids) do
          {:ok, ids} -> where(query, [r], r.id in ^ids)
          :error -> query
        end

      {:ok, query |> paginate(opts) |> Map.update!(:entries, &with_file_types/1)}
    end
  end

  @doc """
  A page of Release Groups you hold, by album artist then year: each
  `%{group, releases}`, its Releases earliest first with their file types.
  """
  def list_release_groups(%Scope{} = scope, opts \\ []) do
    with :ok <- Authorization.authorize(scope, :view_library) do
      query =
        from(g in ReleaseGroup, as: :group, left_join: a in assoc(g, :artist))
        |> album_files(nil, nil)
        |> order_by([group: g, artist: a], [
          fragment("lower(coalesce(?, ?, ''))", a.sort_name, a.name),
          g.year,
          g.title
        ])

      page = paginate(query, opts)
      ids = Enum.map(page.entries, & &1.id)

      releases =
        Repo.all(
          from r in Release,
            where: r.release_group_id in ^ids,
            order_by: [asc_nulls_last: r.year, asc: r.title],
            preload: :artist
        )
        |> with_file_types()
        |> Enum.group_by(& &1.release_group_id)

      {:ok,
       %{page | entries: Enum.map(page.entries, &%{group: &1, releases: releases[&1.id] || []})}}
    end
  end

  @doc """
  The Albums screen (#169): Release Groups you hold, each with its
  editions, `%{entries, total, letters}`. `letters` are the first letters
  of the sort key across every matching album, for the A–Z rail. Options:

    * `:q` - matches the title or the artist's name
    * `:sort` - `:artist` (default), `:title`, `:year` or `:added`; `:dir` `:asc` or `:desc`
    * `:family` - only albums with files that are `:lossless`, `:lossy` or `:hires`
    * `:root` - only albums with files in this Storage Root
    * `:limit` - how many to return, from the first (it grows as you scroll)
  """
  def browse_albums(%Scope{} = scope, opts \\ []) do
    with :ok <- Authorization.authorize(scope, :view_library) do
      query =
        from(g in ReleaseGroup, as: :group, left_join: a in assoc(g, :artist), as: :artist)
        |> album_search(opts[:q])
        |> album_files(opts[:family], opts[:root])

      sort = opts[:sort] || :artist
      dir = opts[:dir] || :asc
      total = Repo.aggregate(query, :count)

      # Years and dates added aren't alphabetical: no rail for them.
      letters =
        if(sort in [:year, :added],
          do: [],
          else:
            Repo.all(query |> select_first_letter(sort) |> distinct(true))
            |> Enum.reject(&is_nil/1)
            |> Enum.map(&if(&1 =~ ~r/^[A-Z]$/, do: &1, else: "#"))
            |> Enum.uniq()
            |> Enum.sort_by(&if(&1 == "#", do: "", else: &1))
        )

      groups =
        Repo.all(
          query
          |> album_order(sort, dir)
          |> limit(^Keyword.get(opts, :limit, 48))
          |> preload([artist: a], artist: a)
        )

      ids = Enum.map(groups, & &1.id)

      releases =
        Repo.all(
          from r in Release,
            where: r.release_group_id in ^ids,
            order_by: [asc_nulls_last: r.year, asc: r.title],
            preload: :artist
        )
        |> with_file_types()
        |> with_links()
        |> Enum.group_by(& &1.release_group_id)

      {:ok,
       %{
         total: total,
         letters: letters,
         entries:
           for(
             g <- groups,
             do: %{group: g, releases: releases[g.id] || [], letter: album_letter(g, sort)}
           )
       }}
    end
  end

  @doc """
  How many albums sort before `letter` with these `browse_albums/2`
  options, so the A–Z rail can load far enough to show it.
  """
  def albums_before(%Scope{} = scope, opts, letter) do
    with :ok <- Authorization.authorize(scope, :view_library) do
      sort = if opts[:sort] == :title, do: :title, else: :artist

      query =
        from(g in ReleaseGroup, as: :group, left_join: a in assoc(g, :artist), as: :artist)
        |> album_search(opts[:q])
        |> album_files(opts[:family], opts[:root])

      # Read backwards, the letters after it come first; "#" sorts first going up.
      before =
        case {letter, opts[:dir]} do
          {"#", :desc} ->
            query |> where_first_letter(sort, :after, "@") |> Repo.aggregate(:count)

          {"#", _asc} ->
            0

          {letter, :desc} ->
            query |> where_first_letter(sort, :after, letter) |> Repo.aggregate(:count)

          {letter, _asc} ->
            query |> where_first_letter(sort, :before, letter) |> Repo.aggregate(:count)
        end

      {:ok, before}
    end
  end

  @doc "How big and long the library's present files are: `%{size, duration_ms}`."
  def album_totals(%Scope{} = scope) do
    with :ok <- Authorization.authorize(scope, :view_library) do
      {:ok,
       Repo.one(
         from f in AudioFile,
           where: is_nil(f.missing_since),
           select: %{
             size: type(coalesce(sum(f.size), 0), :integer),
             duration_ms: type(coalesce(sum(f.duration_ms), 0), :integer)
           }
       )}
    end
  end

  @doc "How many albums you hold have files of each family: `%{lossless, lossy, hires}`."
  def album_families(%Scope{} = scope) do
    with :ok <- Authorization.authorize(scope, :view_library) do
      base = from(g in ReleaseGroup, as: :group)

      {:ok,
       Map.new([:lossless, :lossy, :hires], fn family ->
         {family, Repo.aggregate(album_files(base, family, nil), :count)}
       end)}
    end
  end

  defp album_search(query, q) when q in [nil, ""], do: query

  defp album_search(query, q) do
    like = "%" <> String.replace(q, ~w(\\ % _), &("\\" <> &1)) <> "%"
    where(query, [group: g, artist: a], ilike(g.title, ^like) or ilike(a.name, ^like))
  end

  # Albums you hold: a Release Group listed only in the Discography (no
  # Releases yet) must not appear. Family/root narrow which files count.
  defp album_files(query, family, root) do
    files =
      from r in Release,
        join: t in Track,
        on: t.release_id == r.id,
        join: f in AudioFile,
        on: f.track_id == t.id,
        where: r.release_group_id == parent_as(:group).id and is_nil(f.missing_since)

    files = if root, do: where(files, [_r, _t, f], f.storage_root_id == ^root), else: files
    files = if family, do: where(files, [_r, _t, f], ^family_condition(family)), else: files
    where(query, exists(files))
  end

  # As `Cantella.Library.FileType` tells them apart: FLAC, WAV, AIFF,
  # WavPack and ALAC are lossless; above 16-bit 44.1 kHz is hi-res.
  defp family_condition(family) do
    lossless =
      dynamic(
        [_r, _t, f],
        f.format in [:flac, :wav, :aiff, :wv] or (f.format == :m4a and f.codec == "alac")
      )

    hires =
      dynamic(
        [_r, _t, f],
        ^lossless and not is_nil(f.bit_depth) and not is_nil(f.sample_rate) and
          not (f.bit_depth == 16 and f.sample_rate == 44_100)
      )

    case family do
      :lossy -> dynamic(not (^lossless))
      :lossless -> dynamic(^lossless and not (^hires))
      :hires -> hires
    end
  end

  # The sort key's first letter: the title's, or the artist's sort name's.
  defp select_first_letter(query, :title),
    do: select(query, [group: g], fragment("upper(left(?, 1))", g.title))

  defp select_first_letter(query, _artist),
    do:
      select(query, [artist: a], fragment("upper(left(coalesce(?, ?), 1))", a.sort_name, a.name))

  defp where_first_letter(query, :title, :before, letter),
    do: where(query, [group: g], fragment("upper(left(?, 1))", g.title) < ^letter)

  defp where_first_letter(query, :title, :after, letter),
    do: where(query, [group: g], fragment("upper(left(?, 1))", g.title) > ^letter)

  defp where_first_letter(query, _artist, :before, letter),
    do:
      where(
        query,
        [artist: a],
        fragment("upper(left(coalesce(?, ?), 1))", a.sort_name, a.name) < ^letter
      )

  defp where_first_letter(query, _artist, :after, letter),
    do:
      where(
        query,
        [artist: a],
        fragment("upper(left(coalesce(?, ?), 1))", a.sort_name, a.name) > ^letter
      )

  defp album_order(query, :title, dir),
    do: order_by(query, [group: g], [{^dir, fragment("lower(?)", g.title)}, g.year])

  defp album_order(query, :year, dir),
    do: order_by(query, [group: g, artist: a], [{^nulls(dir), g.year}, a.name, g.title])

  defp album_order(query, :added, dir) do
    order_by(query, [group: g], [
      {^flip(dir),
       fragment(
         "(select max(r.inserted_at) from releases r where r.release_group_id = ?)",
         g.id
       )},
      g.title
    ])
  end

  defp album_order(query, _artist, dir) do
    order_by(query, [group: g, artist: a], [
      {^dir, fragment("lower(coalesce(?, ?, ''))", a.sort_name, a.name)},
      g.year,
      g.title
    ])
  end

  defp nulls(:asc), do: :asc_nulls_last
  defp nulls(:desc), do: :desc_nulls_last

  # Recently added reads newest first unless turned round.
  defp flip(:asc), do: :desc
  defp flip(:desc), do: :asc

  defp album_letter(group, :title), do: letter(group.title)
  defp album_letter(_group, sort) when sort in [:year, :added], do: nil

  defp album_letter(group, _artist),
    do: letter(group.artist && (group.artist.sort_name || group.artist.name))

  defp letter(nil), do: "#"

  defp letter(text) do
    first = text |> String.first() |> String.upcase()
    if first =~ ~r/^[A-Z]$/, do: first, else: "#"
  end

  @doc """
  `releases` gathered by Release Group, in the order the groups first
  appear: `[%{group: nil, releases}]`. A Release with no group yet stands
  alone.
  """
  def by_release_group(releases) do
    key = &(&1.release_group_id || {:alone, &1.id})
    groups = Enum.group_by(releases, key)
    releases |> Enum.map(key) |> Enum.uniq() |> Enum.map(&%{group: nil, releases: groups[&1]})
  end

  @doc "The most recently catalogued Releases."
  def recent_releases(%Scope{} = scope, limit) do
    with :ok <- Authorization.authorize(scope, :view_library) do
      {:ok,
       Repo.all(
         from r in Release,
           order_by: [desc: r.inserted_at, asc: r.title],
           limit: ^limit,
           preload: :artist
       )
       |> with_file_types()}
    end
  end

  @doc """
  How many Releases came into the library each week, for the last `weeks`
  weeks, oldest first: `[{week_start_date, count}]`.
  """
  def added_per_week(%Scope{} = scope, weeks) do
    with :ok <- Authorization.authorize(scope, :view_library) do
      this_week = Date.beginning_of_week(Date.utc_today())
      first = Date.add(this_week, -7 * (weeks - 1))

      counts =
        Repo.all(
          from r in Release,
            where: r.inserted_at >= ^DateTime.new!(first, ~T[00:00:00]),
            group_by: fragment("date_trunc('week', ?)::date", r.inserted_at),
            select: {fragment("date_trunc('week', ?)::date", r.inserted_at), count(r.id)}
        )
        |> Map.new()

      {:ok,
       for(
         i <- 0..(weeks - 1),
         week = Date.add(first, 7 * i),
         do: {week, Map.get(counts, week, 0)}
       )}
    end
  end

  @doc "A Release with its Tracks in order, each with its artist, Recording and Audio Files."
  def get_release(%Scope{} = scope, id) do
    with :ok <- Authorization.authorize(scope, :view_library),
         {:ok, id} <- cast_id(id),
         %Release{} = release <- Repo.get(Release, id) do
      tracks_query =
        from t in Track,
          order_by: [t.disc_number, t.track_number, t.title],
          preload: [
            :artist,
            :recording,
            audio_files: ^from(f in AudioFile, order_by: f.relative_path)
          ]

      [release] = with_file_types([release])
      {:ok, Repo.preload(release, [:artist, tracks: tracks_query])}
    else
      {:error, :unauthorized} = error -> error
      _ -> {:error, :not_found}
    end
  end

  @doc """
  A Release Group with every Release you hold for it, earliest first.
  One held edition is still returned here — the album page redirects to it.
  """
  def get_album(%Scope{} = scope, id) do
    with :ok <- Authorization.authorize(scope, :view_library),
         {:ok, id} <- cast_id(id),
         %ReleaseGroup{} = group <- Repo.get(ReleaseGroup, id) do
      releases =
        from(r in Release,
          where: r.release_group_id == ^id,
          order_by: [asc_nulls_last: r.year, asc: r.title],
          preload: :artist
        )
        |> Repo.all()
        |> with_file_types()

      {:ok, %{group: Repo.preload(group, :artist), releases: releases}}
    else
      {:error, :unauthorized} = error -> error
      _ -> {:error, :not_found}
    end
  end

  @doc "A page of Artists who have Releases or Tracks, by sort name."
  def list_artists(%Scope{} = scope, opts \\ []) do
    with :ok <- Authorization.authorize(scope, :view_library) do
      query =
        from a in Artist,
          as: :a,
          where:
            exists(from r in Release, where: r.artist_id == parent_as(:a).id) or
              exists(from t in Track, where: t.artist_id == parent_as(:a).id),
          order_by: fragment("lower(coalesce(?, ?))", a.sort_name, a.name),
          select: %{
            artist: a,
            releases:
              subquery(from r in Release, where: r.artist_id == parent_as(:a).id, select: count()),
            artwork_hash:
              subquery(
                from r in Release,
                  where: r.artist_id == parent_as(:a).id and not is_nil(r.artwork_hash),
                  order_by: [desc: r.year],
                  limit: 1,
                  select: r.artwork_hash
              )
          }

      {:ok, paginate(query, opts)}
    end
  end

  @doc """
  The Artists screen (#169): everyone in the library, `%{entries, total,
  letters}`. Each entry is `%{artist, releases, artwork_hash, added_at,
  letter}`: how many Releases are theirs, their latest cover, and when
  their newest arrived. `letters` are `[{letter, count}]` across every
  match, by name. Options:

    * `:q` - matches the name
    * `:sort` - `:name` (default), `:albums` (most first) or `:added` (newest first)
    * `:filter` - `:recent` (one added this week) or `:unlinked` (on neither Discogs nor MusicBrainz)
    * `:limit` - how many to return, from the first
  """
  def browse_artists(%Scope{} = scope, opts \\ []) do
    with :ok <- Authorization.authorize(scope, :view_library) do
      query =
        listed_artists()
        |> artist_search(opts[:q])
        |> artist_filter(opts[:filter])

      sort = opts[:sort] || :name

      letters =
        if sort == :name,
          do:
            Repo.all(
              from a in query,
                group_by: fragment("upper(left(coalesce(?, ?), 1))", a.sort_name, a.name),
                select: {fragment("upper(left(coalesce(?, ?), 1))", a.sort_name, a.name), count()}
            )
            |> Enum.group_by(fn {l, _} -> if l =~ ~r/^[A-Z]$/, do: l, else: "#" end, &elem(&1, 1))
            |> Enum.map(fn {l, counts} -> {l, Enum.sum(counts)} end)
            |> Enum.sort_by(fn {l, _} -> if l == "#", do: "", else: l end),
          else: []

      entries =
        Repo.all(
          from a in query,
            order_by: ^artist_order(sort),
            limit: ^Keyword.get(opts, :limit, 60),
            select: %{
              artist: a,
              releases:
                subquery(
                  from r in Release, where: r.artist_id == parent_as(:a).id, select: count()
                ),
              artwork_hash:
                subquery(
                  from r in Release,
                    where: r.artist_id == parent_as(:a).id and not is_nil(r.artwork_hash),
                    order_by: [desc: r.year],
                    limit: 1,
                    select: r.artwork_hash
                ),
              added_at:
                subquery(
                  from r in Release,
                    where: r.artist_id == parent_as(:a).id,
                    select: max(r.inserted_at)
                )
            }
        )
        |> Enum.map(
          &Map.put(&1, :letter, sort == :name && letter(&1.artist.sort_name || &1.artist.name))
        )

      {:ok, %{entries: entries, total: Repo.aggregate(query, :count), letters: letters}}
    end
  end

  @doc """
  The Artists the library lists: those credited on a Release or track, and
  the artists in a split credit (#177), but not the split credits
  themselves.
  """
  def listed_artists do
    from a in Artist,
      as: :a,
      where:
        exists(from r in Release, where: r.artist_id == parent_as(:a).id) or
          exists(from t in Track, where: t.artist_id == parent_as(:a).id) or
          exists(
            from m in Cantella.Catalogue.ArtistSplitMember,
              join: s in Cantella.Catalogue.ArtistSplit,
              on: s.artist_id == m.split_id and s.status == :split,
              where: m.member_id == parent_as(:a).id
          ),
      where:
        not exists(
          from s in Cantella.Catalogue.ArtistSplit,
            where: s.artist_id == parent_as(:a).id and s.status == :split
        )
  end

  @doc "How many Artists sort before `letter` by name, with these options, for the A–Z rail."
  def artists_before(%Scope{} = scope, opts, letter) do
    with :ok <- Authorization.authorize(scope, :view_library),
         {:ok, %{letters: letters}} <- browse_artists(scope, Keyword.put(opts, :limit, 0)) do
      {:ok, letters |> Enum.take_while(fn {l, _} -> l != letter end) |> Enum.sum_by(&elem(&1, 1))}
    end
  end

  defp artist_search(query, q) when q in [nil, ""], do: query

  defp artist_search(query, q) do
    like = "%" <> String.replace(q, ~w(\\ % _), &("\\" <> &1)) <> "%"
    where(query, [a], ilike(a.name, ^like) or ilike(a.sort_name, ^like))
  end

  defp artist_filter(query, :recent) do
    week = DateTime.add(DateTime.utc_now(), -7, :day)

    where(
      query,
      [a],
      exists(from r in Release, where: r.artist_id == parent_as(:a).id and r.inserted_at >= ^week)
    )
  end

  defp artist_filter(query, :unlinked),
    do:
      where(
        query,
        [a],
        not exists(
          from l in Cantella.ExternalLink,
            where:
              l.subject_type == "artist" and l.subject_id == parent_as(:a).id and
                l.status == :linked and l.source in ["discogs", "musicbrainz"]
        )
      )

  defp artist_filter(query, _all), do: query

  defp artist_order(:albums),
    do: [
      desc:
        dynamic(
          [a],
          subquery(from r in Release, where: r.artist_id == parent_as(:a).id, select: count())
        ),
      asc: dynamic([a], fragment("lower(coalesce(?, ?))", a.sort_name, a.name))
    ]

  defp artist_order(:added),
    do: [
      desc_nulls_last:
        dynamic(
          [a],
          subquery(
            from r in Release, where: r.artist_id == parent_as(:a).id, select: max(r.inserted_at)
          )
        ),
      asc: dynamic([a], fragment("lower(coalesce(?, ?))", a.sort_name, a.name))
    ]

  defp artist_order(_name),
    do: [asc: dynamic([a], fragment("lower(coalesce(?, ?))", a.sort_name, a.name))]

  @doc """
  An Artist with their Releases (as album artist), and the other Releases
  they appear on, such as compilations.
  """
  def get_artist(%Scope{} = scope, id) do
    with :ok <- Authorization.authorize(scope, :view_library),
         {:ok, id} <- cast_id(id),
         %Artist{} = artist <- Repo.get(Artist, id) do
      releases =
        Repo.all(from r in Release, where: r.artist_id == ^id, order_by: [r.year, r.title])

      # Their tracks, and those credited to a split credit they're in (#177).
      credited = [id | Enum.map(Cantella.Catalogue.Collaborations.credits_of(id), & &1.id)]

      appears_on =
        Repo.all(
          from r in Release,
            as: :r,
            where:
              (r.artist_id != ^id or is_nil(r.artist_id)) and
                exists(
                  from t in Track,
                    where: t.release_id == parent_as(:r).id and t.artist_id in ^credited
                ),
            order_by: [r.year, r.title],
            preload: :artist
        )
        |> Repo.preload(
          tracks:
            from(t in Track,
              where: t.artist_id in ^credited,
              order_by: [t.disc_number, t.track_number, t.title],
              preload: :artist
            )
        )

      {:ok,
       %{
         artist: artist,
         releases: with_file_types(releases),
         appears_on: with_file_types(appears_on)
       }}
    else
      {:error, :unauthorized} = error -> error
      _ -> {:error, :not_found}
    end
  end

  @doc """
  Artists, Releases and Tracks matching `text`: by substring, full-text
  words, or trigram word similarity (looser than pg_trgm's default 0.6, so
  "bowei" finds Bowie). Best first.
  """
  def search(%Scope{} = scope, text, limit \\ 10) do
    with :ok <- Authorization.authorize(scope, :view_library) do
      text = String.trim(text)

      if String.length(text) < 2 do
        {:ok, %{artists: [], releases: [], tracks: []}}
      else
        {:ok,
         %{
           artists: Repo.all(Artist |> matching(:name, text) |> limit(^limit)),
           releases:
             Release
             |> matching(:title, text)
             |> limit(^limit)
             |> preload(:artist)
             |> Repo.all()
             |> with_file_types(),
           tracks:
             Repo.all(
               Track
               |> matching(:title, text)
               |> limit(^limit)
               |> preload([:artist, :release])
             )
         }}
      end
    end
  end

  @doc """
  Releases to choose from, e.g. where to move tracks to. With fewer than two
  characters typed, the Releases credited to `:artist_id`; otherwise any
  whose title or album artist matches. `:except` leaves one out. Each comes
  with its file types and `track_count`.
  """
  def choose_releases(%Scope{} = scope, text, opts \\ []) do
    with :ok <- Authorization.authorize(scope, :view_library) do
      text = String.trim(text || "")

      query =
        from r in Release,
          left_join: a in assoc(r, :artist),
          limit: 20,
          preload: [artist: a],
          select_merge: %{
            track_count: fragment("(SELECT count(*) FROM tracks t WHERE t.release_id = ?)", r.id)
          }

      query = if opts[:except], do: where(query, [r], r.id != ^opts[:except]), else: query

      query =
        cond do
          String.length(text) < 2 and is_nil(opts[:artist_id]) ->
            where(query, false)

          String.length(text) < 2 ->
            from [r, a] in query,
              where: r.artist_id == ^opts[:artist_id],
              order_by: [r.year, r.title]

          true ->
            contains = "%" <> String.replace(text, ~w(\\ % _), &("\\" <> &1)) <> "%"

            from [r, a] in query,
              where:
                ilike(r.title, ^contains) or ilike(a.name, ^contains) or
                  fragment("word_similarity(?, ?) > 0.45", ^text, r.title) or
                  fragment("word_similarity(?, ?) > 0.45", ^text, a.name),
              order_by: [
                desc:
                  fragment(
                    "greatest(word_similarity(?, ?), word_similarity(?, coalesce(?, '')))",
                    ^text,
                    r.title,
                    ^text,
                    a.name
                  ),
                asc: r.title
              ]
        end

      {:ok, query |> Repo.all() |> with_file_types()}
    end
  end

  defp matching(query, field, text) do
    contains = "%" <> String.replace(text, ~w(\\ % _), &("\\" <> &1)) <> "%"

    from x in query,
      where:
        ilike(field(x, ^field), ^contains) or
          fragment(
            "to_tsvector('simple', ?) @@ plainto_tsquery('simple', ?)",
            field(x, ^field),
            ^text
          ) or
          fragment("word_similarity(?, ?) > 0.45", ^text, field(x, ^field)),
      order_by: [
        desc: fragment("word_similarity(?, ?)", ^text, field(x, ^field)),
        asc: field(x, ^field)
      ]
  end

  # Fills each Release's file_types from its Audio Files that are present.
  # The sources each Release is linked to, for the Albums screen's marks.
  defp with_links([]), do: []

  defp with_links(releases) do
    ids = Enum.map(releases, & &1.id)

    linked =
      Repo.all(
        from l in Cantella.ExternalLink,
          where: l.subject_type == "release" and l.subject_id in ^ids and l.status == :linked,
          where: l.source in ["discogs", "musicbrainz"],
          select: {l.subject_id, l.source}
      )
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    Enum.map(releases, &%{&1 | linked: Enum.sort(Map.get(linked, &1.id, []))})
  end

  defp with_file_types([]), do: []

  defp with_file_types(releases) do
    ids = Enum.map(releases, & &1.id)

    by_release =
      Repo.all(
        from f in AudioFile,
          join: t in Track,
          on: f.track_id == t.id,
          where: t.release_id in ^ids and is_nil(f.missing_since),
          select: {t.release_id, f}
      )
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    Enum.map(releases, fn release ->
      %{release | file_types: by_release |> Map.get(release.id, []) |> sorted_types()}
    end)
  end

  # The distinct types among `files`, best first.
  defp sorted_types(files) do
    files
    |> Enum.group_by(&FileType.of/1)
    |> Enum.map(fn {type, files} -> {type, average_bitrate(files)} end)
    |> FileType.sort()
  end

  defp average_bitrate(files) do
    case Enum.reject(files, &is_nil(&1.bitrate)) do
      [] -> nil
      known -> div(Enum.sum_by(known, & &1.bitrate), length(known))
    end
  end

  @doc """
  The Copies of a Release with its Tracks and Audio Files preloaded: one per
  file type present, best first, with how many of its Tracks that type
  holds and the folders it's in.
  """
  def copies(%Release{tracks: tracks}) when is_list(tracks) do
    files =
      for track <- tracks, file <- track.audio_files, is_nil(file.missing_since), do: file

    by_type = Enum.group_by(files, &FileType.of/1)

    files
    |> sorted_types()
    |> Enum.map(fn type ->
      files = by_type[type]

      %{
        type: type,
        tracks: files |> Enum.map(& &1.track_id) |> Enum.uniq() |> length(),
        folders: files |> Enum.map(&Path.dirname(&1.relative_path)) |> Enum.uniq() |> Enum.sort()
      }
    end)
  end

  @doc "Whether a Track is held more than once as the same file type: a Duplicate."
  def duplicate?(%Track{audio_files: files}) when is_list(files) do
    files
    |> Enum.reject(& &1.missing_since)
    |> Enum.frequencies_by(&FileType.of/1)
    |> Enum.any?(fn {_type, n} -> n > 1 end)
  end

  defp paginate(query, opts) do
    per_page = Keyword.get(opts, :per_page, 48)

    total =
      Repo.aggregate(exclude(query, :select) |> exclude(:order_by) |> exclude(:preload), :count)

    total_pages = max(div(total + per_page - 1, per_page), 1)
    page = opts |> Keyword.get(:page, 1) |> max(1) |> min(total_pages)

    entries = Repo.all(query |> offset(^((page - 1) * per_page)) |> limit(^per_page))
    %{entries: entries, page: page, total_pages: total_pages, total: total}
  end

  defp cast_id(id) do
    case Ecto.UUID.cast(id) do
      {:ok, id} -> {:ok, id}
      :error -> :error
    end
  end
end
