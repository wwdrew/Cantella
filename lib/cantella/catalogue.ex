defmodule Cantella.Catalogue do
  @moduledoc """
  Artists, Releases, Recordings and Tracks, built from embedded tags.

  How files are grouped:

    * **Release:** by MusicBrainz release ID, or else by album artist, album
      title and year. A compilation with no album artist belongs to
      "Various Artists". Discs are part of one Release.
    * **Track:** by disc and track number within its Release (or title when
      there's no number). Two Audio Files on one Track are a Duplicate.
    * **Recording:** one per Track, unless Tracks carry the same MusicBrainz
      recording ID (ADR-0003). Never merged on tag text.

  Rebuilding is idempotent: a file whose tags changed moves to its new
  place, and anything left with no files is removed.
  """

  import Ecto.Query

  alias Cantella.{Activity, Authorization, Repo}
  alias Cantella.Accounts.Scope

  alias Cantella.Catalogue.{
    Artist,
    Artwork,
    CatalogueWorker,
    Grouping,
    Recording,
    Release,
    ReleaseGroup
  }

  alias Cantella.Catalogue.{TagFields, Track}
  alias Cantella.Library.{AudioFile, FileType, StorageRoot}
  alias Cantella.Tagging.Pending

  @various_artists_mbid "89ad4ac3-39f7-470e-963a-56509c546377"

  @doc "Queues cataloguing the root's Audio Files that need it."
  def start_cataloguing(%StorageRoot{} = root) do
    {:ok, _job} =
      %{storage_root_id: root.id}
      |> CatalogueWorker.new(meta: %{label: "Updating the catalogue · #{root.name}"})
      |> Oban.insert()

    Activity.broadcast_change()
    :ok
  end

  @doc """
  Catalogues every present, read Audio File in the root that hasn't been
  catalogued since it was last read, then removes catalogue entries left
  without files. Does nothing for a removed root.
  """
  def perform_cataloguing(root_id, on_progress \\ fn _done, _total -> :ok end) do
    ids =
      Repo.all(
        from f in AudioFile,
          join: r in assoc(f, :storage_root),
          where:
            f.storage_root_id == ^root_id and is_nil(r.detached_at) and
              is_nil(f.missing_since) and is_nil(f.catalogued_at) and
              not is_nil(f.inspected_at),
          order_by: f.relative_path,
          select: f.id
      )

    total = length(ids)
    on_progress.(0, total)

    Process.put(:catalogue_folders, %{})
    Process.put(:catalogue_releases, MapSet.new())

    try do
      Pending.preloaded(fn ->
        # Their Releases first take the files' current Edition details, so
        # a changed catalogue number doesn't look like another edition.
        ids |> releases_of() |> gather!()

        ids
        |> Enum.chunk_every(200)
        |> Enum.reduce(0, fn chunk, done ->
          Repo.all(from f in AudioFile, where: f.id in ^chunk)
          |> Enum.each(&catalogue_file!/1)

          done = done + length(chunk)
          on_progress.(done, total)
          done
        end)

        gather!(Process.get(:catalogue_releases))
      end)
    after
      Process.delete(:catalogue_folders)
      Process.delete(:catalogue_releases)
    end

    remove_orphans!()
    Grouping.regroup!()
    Artwork.refresh_pending()
    Cantella.Discogs.after_cataloguing()
    Cantella.MusicBrainz.after_cataloguing()
    Cantella.AcoustID.after_cataloguing()
    Cantella.ReplayGain.queue_sweep()
    Cantella.Acquisition.after_cataloguing()
    Cantella.Catalogue.Collaborations.queue_due()
    :ok
  end

  @doc """
  Queues cataloguing for every Storage Root with present files that were
  read but not catalogued since, e.g. after an upgrade asked for it.
  """
  def resume do
    Repo.all(
      from r in StorageRoot,
        as: :r,
        where:
          is_nil(r.detached_at) and
            exists(
              from f in AudioFile,
                where:
                  f.storage_root_id == parent_as(:r).id and is_nil(f.missing_since) and
                    is_nil(f.catalogued_at) and not is_nil(f.inspected_at)
            )
    )
    |> Enum.each(&start_cataloguing/1)
  end

  @doc """
  Catalogues a Release's present files again after Cantella wrote their
  tags, keeping the Release itself (ADR-0009): when all its files now say
  the same new title, album artist or year, its grouping key follows them,
  so an edit doesn't make a new Release. If another Release already has
  that key, the files join it. When only some files changed, as when
  tracks are moved to another Release, the Release stays put and those
  files leave it.
  """
  def recatalogue_release!(release_id) do
    with %Release{} = release <- Repo.get(Release, release_id) do
      files =
        Repo.all(
          from f in AudioFile,
            join: t in Track,
            on: f.track_id == t.id,
            where: t.release_id == ^release.id and is_nil(f.missing_since),
            order_by: f.relative_path
        )

      Process.put(:catalogue_folders, %{})
      Process.put(:catalogue_releases, MapSet.new([release.id]))

      try do
        Pending.preloaded(fn ->
          gather!(MapSet.new([release.id]))
          rekey!(release, files)
          Enum.each(files, &catalogue_file!/1)
          gather!(Process.get(:catalogue_releases))
        end)
      after
        Process.delete(:catalogue_folders)
        Process.delete(:catalogue_releases)
      end

      remove_orphans!()
      Grouping.regroup!()
      Artwork.refresh_pending()
    end

    :ok
  end

  defp rekey!(_release, []), do: :ok

  defp rekey!(release, files) do
    {:ok, _} =
      Repo.transact(fn ->
        lock_catalogue!()

        keys =
          files
          |> Enum.map(fn file ->
            fields = effective_fields(file)

            if fields.album do
              artist =
                fields.artist && artist!(fields.artist, fields.artist_mbid, fields.artist_sort)

              grouping_key(fields, album_artist!(file, fields, artist))
            end
          end)
          |> Enum.uniq()

        with [new_key] when is_binary(new_key) <- keys,
             true <- new_key != release.grouping_key,
             false <- Repo.exists?(from r in Release, where: r.grouping_key == ^new_key) do
          release |> Ecto.Changeset.change(grouping_key: new_key) |> Repo.update!()
        end

        {:ok, :done}
      end)

    :ok
  end

  @doc "The key a Release with these fields and album artist is grouped by."
  def grouping_key_for(fields, album_artist), do: grouping_key(fields, album_artist)

  # Cataloguing runs from Scans' catalogue jobs, tag writes and discards,
  # which can overlap: two of them creating the same new Artist or Release
  # at once would collide. Each file's update takes this lock for its
  # transaction, so they take turns.
  defp lock_catalogue!, do: Repo.query!("SELECT pg_advisory_xact_lock(hashtext('catalogue'))")

  # A file's tags, with any Tag Changes it doesn't have yet applied, so an
  # edit stands in the catalogue before it reaches the file (ADR-0009).
  defp effective_fields(file),
    do:
      file.tags
      |> Kernel.||(%{})
      |> TagFields.extract()
      |> TagFields.apply_edits(Pending.edits(file.id))

  @doc """
  Renames an Artist in place after an Artist edit was written, so it keeps
  its page and links (ADR-0009). If another Artist already has that name,
  nothing changes here: cataloguing moves the files to that Artist.
  """
  def rename_artist!(artist_id, name) do
    name_key = key(name)

    with %Artist{} = artist <- Repo.get(Artist, artist_id),
         false <-
           Repo.exists?(from a in Artist, where: a.name_key == ^name_key and a.id != ^artist_id) do
      artist |> Ecto.Changeset.change(name: name, name_key: name_key) |> Repo.update!()
    end

    :ok
  end

  @doc "Places one Audio File in the catalogue from its tags."
  def catalogue_file!(%AudioFile{} = file) do
    fields = effective_fields(file)

    {:ok, file} =
      Repo.transact(fn ->
        lock_catalogue!()
        artist = fields.artist && artist!(fields.artist, fields.artist_mbid, fields.artist_sort)
        {track, recording} = place(file, fields, artist)

        file =
          file
          |> Ecto.Changeset.change(
            track_id: track && track.id,
            recording_id: recording.id,
            catalogued_at: DateTime.utc_now(:second)
          )
          |> Repo.update!()

        {:ok, file}
      end)

    file
  end

  # Files without an album tag get a Recording but no Track or Release.
  defp place(file, %{album: nil} = fields, artist) do
    recording = recording!(fields, artist, file, own_recording(file))
    {nil, recording}
  end

  defp place(file, fields, artist) do
    album_artist = album_artist!(file, fields, artist)

    case better_copy_track(file, fields, album_artist) do
      # A better Copy of this Track decides its values; this file joins it.
      %Track{} = track -> {track, Repo.get!(Recording, track.recording_id)}
      nil -> place_values(file, fields, artist, album_artist)
    end
  end

  defp better_copy_track(file, fields, album_artist) do
    with %Release{} = release <-
           Repo.get_by(Release, grouping_key: grouping_key(fields, album_artist)),
         %Track{} = track <-
           Repo.get_by(Track, release_id: release.id, position_key: position_key(fields, file)),
         others =
           Repo.all(
             from f in AudioFile,
               where: f.track_id == ^track.id and f.id != ^file.id and is_nil(f.missing_since)
           ),
         true <- Enum.any?(others, &better_copy?(&1, file)) do
      track
    else
      _ -> nil
    end
  end

  defp better_copy?(a, b) do
    {type_a, type_b} = {FileType.of(a), FileType.of(b)}
    type_a != type_b and hd(FileType.sort([{type_b, b.bitrate}, {type_a, a.bitrate}])) == type_a
  end

  defp place_values(file, fields, artist, album_artist) do
    release = release!(fields, album_artist)

    if touched = Process.get(:catalogue_releases),
      do: Process.put(:catalogue_releases, MapSet.put(touched, release.id))

    {existing, attrs} = track_position(release, fields, artist, file)

    reusable =
      (existing &&
         Repo.one(
           from r in Recording, where: r.id == ^existing.recording_id and is_nil(r.musicbrainz_id)
         )) || own_recording(file)

    recording = recording!(fields, artist, file, reusable)

    track =
      upsert!(
        existing || struct(Track, Map.take(attrs, [:release_id, :position_key])),
        Map.put(attrs, :recording_id, recording.id)
      )

    {track, recording}
  end

  ## Artists

  defp album_artist!(file, fields, artist) do
    cond do
      various?(fields.album_artist) or (fields.compilation and is_nil(fields.album_artist)) ->
        various_artists!()

      fields.album_artist ->
        artist!(fields.album_artist, fields.album_artist_mbid, fields.album_artist_sort)

      fields.release_mbid ->
        artist

      true ->
        folder_artist!(file, fields) || artist
    end
  end

  defp various_artists!, do: artist!("Various Artists", @various_artists_mbid, nil)

  # Without an album artist tag, an album is credited to the artist on at
  # least half of its tracks: those in its folder (disc folders count as
  # one) with the same album and year. Ties go to the earlier track. With
  # no such artist it's by Various Artists. So one "feat." track doesn't
  # split an album, and FLAC and MP3 folders of it still group together.
  defp folder_artist!(file, fields) do
    credits =
      file
      |> album_folder_fields()
      |> Enum.filter(
        &(key(&1.album) == key(fields.album) and &1.year == fields.year and
            is_nil(&1.album_artist) and not &1.compilation and is_nil(&1.release_mbid) and
            &1.artist != nil)
      )

    case credits do
      [] ->
        nil

      credits ->
        # Most tracks first, then whoever comes first on the album.
        top =
          credits
          |> Enum.group_by(&key(&1.artist))
          |> Map.values()
          |> Enum.min_by(fn tracks ->
            {-length(tracks), Enum.min(Enum.map(tracks, &{&1.disc_number, &1.track_number || 0}))}
          end)

        if length(top) * 2 >= length(credits) do
          first = hd(top)
          artist!(first.artist, first.artist_mbid, first.artist_sort)
        else
          various_artists!()
        end
    end
  end

  @disc_folder ~r/^(cd|dis[ck])\s*\d+\b/i

  # The tag fields of the present Audio Files in `file`'s album folder.
  # Cached for the length of a cataloguing run, when there is one.
  defp album_folder_fields(file) do
    dir = album_folder(file.relative_path)
    cache_key = {file.storage_root_id, dir}

    case Process.get(:catalogue_folders) do
      %{^cache_key => fields} ->
        fields

      cache ->
        fields =
          Repo.all(
            from f in AudioFile,
              where:
                f.storage_root_id == ^file.storage_root_id and is_nil(f.missing_since) and
                  fragment("? ~* ?", f.relative_path, ^folder_pattern(dir)),
              select: f.tags
          )
          |> Enum.map(&TagFields.extract/1)

        if cache, do: Process.put(:catalogue_folders, Map.put(cache, cache_key, fields))
        fields
    end
  end

  defp album_folder(relative_path) do
    dir = Path.dirname(relative_path)

    if dir != "." and Regex.match?(@disc_folder, Path.basename(dir)),
      do: Path.dirname(dir),
      else: dir
  end

  # Files directly in `dir`, or in a disc folder inside it.
  defp folder_pattern(dir) do
    prefix = if dir == ".", do: "", else: Regex.escape(dir) <> "/"
    "^#{prefix}([^/]+|(cd|dis[ck]) *[0-9]+([^0-9a-z_][^/]*)?/[^/]+)$"
  end

  defp various?(nil), do: false
  defp various?(name), do: key(name) in ["various artists", "various", "va"]

  @doc "The Artist of this name, made if there's none (#177: an artist in a split credit)."
  def artist_named!(name), do: artist!(name, nil, nil)

  # By MusicBrainz ID when known, adopting a same-named artist without one;
  # otherwise by name.
  defp artist!(name, mbid, sort_name) do
    name_key = key(name)

    existing =
      if mbid do
        Repo.one(from a in Artist, where: a.musicbrainz_id == ^mbid) ||
          Repo.one(from a in Artist, where: a.name_key == ^name_key and is_nil(a.musicbrainz_id))
      else
        Repo.one(from a in Artist, where: a.name_key == ^name_key and is_nil(a.musicbrainz_id)) ||
          Repo.one(
            from a in Artist, where: a.name_key == ^name_key, order_by: a.inserted_at, limit: 1
          )
      end

    changes = %{name: name, name_key: name_key}
    changes = if sort_name, do: Map.put(changes, :sort_name, sort_name), else: changes
    changes = if mbid, do: Map.put(changes, :musicbrainz_id, mbid), else: changes

    upsert!(existing || %Artist{}, changes)
  end

  ## Releases and Tracks

  # Releases with the same album artist, title and year are one Release,
  # unless their files carry differing Edition details (catalogue number,
  # barcode or media): then each edition is its own Release, keyed
  # "…|ed:…". A missing value never differs, so a file that says nothing
  # about its edition joins the plain Release, or the only edition there is.
  defp grouping_key(fields, album_artist) do
    if fields.release_mbid do
      "mb:#{fields.release_mbid}"
    else
      base = "tags:#{album_artist && album_artist.name_key}|#{key(fields.album)}|#{fields.year}"
      edition_key(base, edition(fields))
    end
  end

  @split_by [:catalog_number, :barcode, :media]

  defp edition(values), do: Map.new(@split_by, &{&1, comparable(Map.get(values, &1))})

  # INDIE045CD, "INDIE 045 CD" and "indie-045-cd" are one catalogue number.
  defp comparable(nil), do: nil

  defp comparable(value) do
    case value |> String.downcase() |> String.replace(~r/[\s._\/-]/u, "") do
      "" -> nil
      value -> value
    end
  end

  defp edition_key(base, edition) do
    candidates =
      Repo.all(
        from r in Release,
          where:
            r.grouping_key == ^base or
              fragment("starts_with(?, ?)", r.grouping_key, ^"#{base}|ed:"),
          order_by: [desc: r.grouping_key == ^base, asc: r.inserted_at]
      )

    own = "#{base}|ed:#{Enum.map_join(@split_by, ";", &(edition[&1] || ""))}"

    cond do
      Enum.all?(edition, fn {_field, value} -> is_nil(value) end) ->
        case candidates do
          [%Release{grouping_key: key} | _] -> key
          [] -> base
        end

      found = Enum.find(candidates, &(&1.grouping_key == own)) ->
        found.grouping_key

      found = Enum.find(candidates, &compatible?(edition(&1), edition)) ->
        found.grouping_key

      candidates == [] ->
        base

      true ->
        own
    end
  end

  defp compatible?(a, b),
    do:
      Enum.all?(@split_by, fn field ->
        is_nil(a[field]) or is_nil(b[field]) or a[field] == b[field]
      end)

  defp release!(fields, album_artist) do
    grouping_key = grouping_key(fields, album_artist)
    existing = Repo.one(from r in Release, where: r.grouping_key == ^grouping_key)

    upsert!(existing || %Release{grouping_key: grouping_key}, %{
      title: fields.album,
      artist_id: album_artist && album_artist.id,
      date: fields.date,
      year: fields.year,
      compilation: fields.compilation or various?(album_artist && album_artist.name),
      musicbrainz_id: fields.release_mbid,
      artwork_checked_at: nil
    })
    |> fill_in(fields)
  end

  @gathered TagFields.edition_fields() ++
              [:release_group_mbid, :discogs_master_id, :discogs_release_id]

  # Edition details and grouping IDs are filled in as files arrive, never
  # cleared by a file that lacks them; `gather!/1` settles them once the
  # Release's files are all in.
  defp fill_in(release, fields) do
    changes =
      for field <- @gathered,
          is_nil(Map.get(release, field)),
          value = Map.get(fields, field),
          value != nil,
          into: %{},
          do: {field, value}

    if changes == %{}, do: release, else: upsert!(release, changes)
  end

  defp releases_of(file_ids) do
    Repo.all(
      from f in AudioFile,
        join: t in Track,
        on: f.track_id == t.id,
        where: f.id in ^file_ids,
        distinct: true,
        select: t.release_id
    )
    |> MapSet.new()
  end

  # Each Release's Edition details and grouping IDs as most of its present
  # files give them, waiting edits included.
  defp gather!(release_ids) do
    tags =
      Repo.all(
        from f in AudioFile,
          join: t in Track,
          on: f.track_id == t.id,
          where: t.release_id in ^MapSet.to_list(release_ids) and is_nil(f.missing_since),
          select: {t.release_id, f}
      )
      |> Enum.group_by(&elem(&1, 0), &effective_fields(elem(&1, 1)))

    for {id, fields} <- tags do
      values =
        Map.new(@gathered, fn field ->
          common =
            fields
            |> Enum.map(&Map.get(&1, field))
            |> Enum.reject(&is_nil/1)
            |> Enum.frequencies()
            |> Enum.max_by(&elem(&1, 1), fn -> {nil, 0} end)

          {field, elem(common, 0)}
        end)

      Repo.update_all(from(r in Release, where: r.id == ^id), set: Map.to_list(values))
    end

    :ok
  end

  # The Track at this file's position on the Release, if there is one yet,
  # and what it should hold.
  defp track_title(fields, file),
    do: fields.title || Path.rootname(Path.basename(file.relative_path))

  defp position_key(fields, file) do
    if fields.track_number,
      do: "#{fields.disc_number}:#{fields.track_number}",
      else: "#{fields.disc_number}:#{key(track_title(fields, file))}"
  end

  defp track_position(release, fields, artist, file) do
    title = track_title(fields, file)
    position_key = position_key(fields, file)

    existing =
      Repo.one(
        from t in Track, where: t.release_id == ^release.id and t.position_key == ^position_key
      )

    {existing,
     %{
       release_id: release.id,
       position_key: position_key,
       title: title,
       artist_id: artist && artist.id,
       disc_number: fields.disc_number,
       track_number: fields.track_number
     }}
  end

  ## Recordings

  # The file's current Recording, if it can follow the file to a new place:
  # not MusicBrainz-identified, and no other file's Track relies on it.
  defp own_recording(%AudioFile{recording_id: nil}), do: nil

  defp own_recording(file) do
    Repo.one(
      from r in Recording,
        as: :r,
        where:
          r.id == ^file.recording_id and is_nil(r.musicbrainz_id) and
            not exists(
              from t in Track,
                join: f in AudioFile,
                on: f.track_id == t.id,
                where: t.recording_id == parent_as(:r).id and f.id != ^file.id
            )
    )
  end

  # A MusicBrainz recording ID, from the tags or else AcoustID's sure match
  # (ADR-0003), joins Tracks to one Recording. Otherwise the Track (or
  # file) keeps its own, unless that one is MusicBrainz-identified and this
  # file no longer says so.
  defp recording!(fields, artist, file, reusable) do
    changes = %{
      title: fields.title || Path.rootname(Path.basename(file.relative_path)),
      artist_id: artist && artist.id,
      length_ms: file.duration_ms
    }

    if mbid = fields.recording_mbid || Cantella.AcoustID.recording_for(file) do
      existing = Repo.one(from r in Recording, where: r.musicbrainz_id == ^mbid)
      upsert!(existing || %Recording{musicbrainz_id: mbid}, changes)
    else
      upsert!(reusable || %Recording{}, changes)
    end
  end

  ## Cleaning up

  @doc false
  def remove_orphans! do
    Repo.delete_all(
      from t in Track,
        as: :t,
        where: not exists(from f in AudioFile, where: f.track_id == parent_as(:t).id)
    )

    Repo.delete_all(
      from r in Recording,
        as: :r,
        where:
          not exists(from t in Track, where: t.recording_id == parent_as(:r).id) and
            not exists(from f in AudioFile, where: f.recording_id == parent_as(:r).id)
    )

    Repo.delete_all(
      from r in Release,
        as: :r,
        where: not exists(from t in Track, where: t.release_id == parent_as(:r).id)
    )

    Repo.delete_all(
      from a in Artist,
        as: :a,
        # An Artist someone added is kept until they remove it.
        where: is_nil(a.added_at),
        # One of the artists in a split credit (#177) stays with it.
        where:
          not exists(from r in Release, where: r.artist_id == parent_as(:a).id) and
            not exists(from t in Track, where: t.artist_id == parent_as(:a).id) and
            not exists(from r in Recording, where: r.artist_id == parent_as(:a).id) and
            not exists(
              from m in Cantella.Catalogue.ArtistSplitMember,
                where: m.member_id == parent_as(:a).id
            )
    )

    Cantella.Discogs.remove_orphans!()
    Cantella.MusicBrainz.remove_orphans!()
  end

  ## Reading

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
  A page of Release Groups, by album artist then year: each `%{group,
  releases}`, its Releases earliest first with their file types.
  """
  def list_release_groups(%Scope{} = scope, opts \\ []) do
    with :ok <- Authorization.authorize(scope, :view_library) do
      query =
        from g in ReleaseGroup,
          left_join: a in assoc(g, :artist),
          order_by: [
            fragment("lower(coalesce(?, ?, ''))", a.sort_name, a.name),
            g.year,
            g.title
          ]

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

  defp album_files(query, nil, nil), do: query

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

  # As `Cantella.Library.FileType` tells them apart: FLAC and ALAC are
  # lossless; above 16-bit 44.1 kHz is hi-res.
  defp family_condition(family) do
    lossless =
      dynamic([_r, _t, f], f.format == :flac or (f.format == :m4a and f.codec == "alac"))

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

  @doc "The Track an Audio File is on, with its Release and artists, or nil."
  def track_for(%AudioFile{track_id: nil}), do: nil

  def track_for(%AudioFile{track_id: id}) do
    Repo.one(from t in Track, where: t.id == ^id, preload: [:artist, release: :artist])
  end

  defp upsert!(struct, changes) do
    struct |> Ecto.Changeset.change(changes) |> Repo.insert_or_update!()
  end

  @doc "How names are compared: Unicode-normalised, lower case, single spaces."
  def key(nil), do: ""

  def key(text) do
    text
    |> String.normalize(:nfc)
    |> String.downcase()
    |> String.split()
    |> Enum.join(" ")
  end
end
