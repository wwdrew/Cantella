defmodule Cantella.Catalogue.Placer do
  @moduledoc false
  # Placing one Audio File into Artists, Releases, Tracks and Recordings.

  import Ecto.Query

  alias Cantella.Repo
  alias Cantella.Catalogue.{Artist, ArtistMerge, Names, Recording, Release, Run, TagFields, Track}
  alias Cantella.Library.{AudioFile, FileType}
  alias Cantella.Tagging.Pending

  @various_artists_mbid "89ad4ac3-39f7-470e-963a-56509c546377"
  # Edition details that make two Releases of one album.
  @split_by [:catalog_number, :barcode, :media]

  @doc "The key a Release with these fields and album artist is grouped by."
  def grouping_key_for(fields, album_artist), do: grouping_key(fields, album_artist)

  # Cataloguing runs from Scans' catalogue jobs, tag writes and discards,
  # which can overlap: two of them creating the same new Artist or Release
  # at once would collide. Each file's update takes this lock for its
  # transaction, so they take turns.
  defp lock_catalogue!, do: Repo.query!("SELECT pg_advisory_xact_lock(hashtext('catalogue'))")

  # A file's tags, with any Tag Changes it doesn't have yet applied, so an
  # edit stands in the catalogue before it reaches the file (ADR-0009).
  # Catalogue numbers stuck in the album title or album folder name are
  # peeled into the catalogue-number field so each edition is its own
  # Release — not three FLAC "copies" of one.
  defp effective_fields(file, run),
    do:
      (file.tags || %{})
      |> with_cue(file)
      |> TagFields.extract()
      |> TagFields.apply_edits(Pending.edits(file.id))
      |> peel_album_catalog()
      |> peel_folder_catalog(file)
      |> one_year(file, run)
      |> in_box(file)
      |> one_set(file, run)
      |> one_number(file, run)

  # A disc ripped as one file often has no tags of its own: its cue sheet
  # holds the album, performer, date and genre (#206). Those place it, so
  # it's an album whose disc image can be split. The file's own tags win.
  defp with_cue(tags, file) do
    if TagFields.extract(tags).album, do: tags, else: cue_tags(tags, file)
  end

  defp cue_tags(tags, file) do
    %{storage_root: root} = Repo.preload(file, :storage_root)

    case Cantella.Splitting.cue_for(Path.join(root.path, file.relative_path)) do
      {:ok, _path, %{tags: disc}} ->
        own = Map.new(tags, fn {k, v} -> {String.downcase(k), v} end)

        %{
          "album" => disc[:title],
          "artist" => disc[:performer],
          "albumartist" => disc[:performer],
          "date" => disc[:date],
          "genre" => disc[:genre]
        }
        |> Enum.reject(fn {_key, value} -> value in [nil, ""] end)
        |> Map.new(fn {key, value} -> {key, [value]} end)
        |> Map.merge(own)

      _none ->
        tags
    end
  end

  defp peel_album_catalog(%{album: album} = fields) when is_binary(album) do
    case Names.peel_catalog(album) do
      {^album, _} ->
        fields

      {clean, catno} ->
        fields
        |> Map.put(:album, clean)
        |> Map.put(:catalog_number, fields.catalog_number || catno)
    end
  end

  defp peel_album_catalog(fields), do: fields

  # Folder names like "Dos Dedos Mis Amigos (CDBRED 569)" carry the
  # catalogue number when the tags don't. Only used when the folder's
  # peeled title matches the album tag, so a differently named sibling
  # folder can't invent a catno for this Release.
  defp peel_folder_catalog(%{catalog_number: catno} = fields, _file) when is_binary(catno),
    do: fields

  defp peel_folder_catalog(fields, file) do
    folder = Path.basename(album_folder(file.relative_path))

    case Names.peel_catalog(folder) do
      {base, catno} when is_binary(catno) ->
        if album_matches_folder?(fields.album, base),
          do: Map.put(fields, :catalog_number, catno),
          else: fields

      _ ->
        fields
    end
  end

  defp album_matches_folder?(nil, _base), do: false

  # The folder may lead with the artist or year: "Carcass - Surgical Steel".
  defp album_matches_folder?(album, base) do
    album = Names.key(Names.peel_album(album))
    base = Names.key(base)

    base == album or String.ends_with?(base, " - " <> album) or
      (letters(album) != "" and letters(base) == letters(album))
  end

  # Folder names swap characters a path can't hold ("/" becomes "／", a
  # trailing "?" goes), so compare letters and digits only.
  defp letters(text), do: String.replace(text, ~r/[^\p{L}\p{N}]+/u, "")

  @doc "Places one Audio File in the catalogue from its tags."
  def catalogue_file!(%AudioFile{} = file, run \\ nil) do
    fields = effective_fields(file, run)

    {:ok, file} =
      Repo.transact(fn ->
        lock_catalogue!()
        artist = fields.artist && artist!(fields.artist, fields.artist_mbid, fields.artist_sort)
        {track, recording} = place(file, fields, artist, run)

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

  # A compilation is often tagged with each song's own year. Within one
  # album folder those are still one album, dated by its latest song, as
  # long as nothing says they're two: tracks claiming one place, or
  # differing Edition details.
  defp one_year(%{album: album, release_mbid: nil} = fields, file, run) when is_binary(album) do
    case Map.get(mixed_years(file, run), album_of(fields)) do
      nil -> fields
      found -> Map.merge(fields, found)
    end
  end

  defp one_year(fields, _file, _run), do: fields

  defp album_of(fields),
    do: {Names.key(Names.peel_album(fields.album)), Names.key(fields.album_artist || "")}

  # The albums in `file`'s album folder whose tracks differ in year:
  # album => the latest year and date, and the files.
  defp mixed_years(file, run) do
    dir = album_folder(file.relative_path)

    Run.memo(run, {:years, file.storage_root_id, dir}, fn ->
      from(f in folder_files(file.storage_root_id, dir),
        select: {f.id, f.relative_path, f.tags}
      )
      |> Repo.all()
      |> Enum.map(fn {id, path, tags} ->
        fields = (tags || %{}) |> TagFields.extract() |> TagFields.apply_edits(Pending.edits(id))
        {id, path, fields}
      end)
      |> Enum.filter(fn {_id, _path, f} -> f.album && is_nil(f.release_mbid) end)
      |> Enum.group_by(fn {_id, _path, f} -> album_of(f) end)
      |> Enum.flat_map(&mixed_year/1)
      |> Map.new()
    end)
  end

  defp mixed_year({album, files}) do
    years = files |> Enum.map(fn {_, _, f} -> f.year end) |> Enum.uniq()
    latest = years |> Enum.reject(&is_nil/1) |> Enum.max(fn -> nil end)

    if length(years) > 1 and latest != nil and one_album?(files) do
      date =
        files
        |> Enum.filter(fn {_, _, f} -> f.year == latest end)
        |> Enum.map(fn {_, _, f} -> f.date end)
        |> Enum.max()

      [{album, %{year: latest, date: date, folder_files: Enum.map(files, &elem(&1, 0))}}]
    else
      []
    end
  end

  defp one_album?(files) do
    one_edition? =
      Enum.all?(@split_by, fn field ->
        files
        |> Enum.map(fn {_, _, f} -> comparable(Map.get(f, field)) end)
        |> Enum.reject(&is_nil/1)
        |> Enum.uniq()
        |> length() <= 1
      end)

    one_edition? and
      files
      |> Enum.filter(fn {_, _, f} -> f.track_number end)
      |> Enum.group_by(
        fn {_, path, f} -> {Path.dirname(path), f.disc_number, f.track_number} end,
        fn {_, path, f} -> Names.key(track_title(f, %{relative_path: path})) end
      )
      |> Enum.all?(fn {_place, titles} -> length(Enum.uniq(titles)) == 1 end)
  end

  # Discs of one set share a folder: "Absolute Dissent (0602527366425)"
  # holds disc 1 as that album and disc 2 tagged as its own bonus album.
  # When a folder's differently named albums by one album artist take
  # different disc numbers, they are one Release, as the folder says, and
  # the discs after the first take the album, year, IDs and edition
  # details of the one that carries a MusicBrainz ID (else the first
  # disc). Their tags are not touched; each disc keeps its own name.
  defp one_set(%{box_key: _} = fields, _file, _run), do: fields
  defp one_set(%{album: nil} = fields, _file, _run), do: fields

  defp one_set(fields, file, run) do
    case Map.get(folder_sets(file, run), Names.key(Names.peel_album(fields.album))) do
      nil -> fields
      lead -> Map.merge(fields, lead)
    end
  end

  # Discs of one album that each carry their own catalogue number (PHCD-29 on
  # disc 1, PHCD-29X on disc 2) are one album, not an edition each: the
  # album's number is the first disc's. Only when every disc names one number
  # and no number is on two discs.
  defp one_number(%{box_key: _} = fields, _file, _run), do: fields
  defp one_number(%{album: nil} = fields, _file, _run), do: fields

  defp one_number(fields, file, run) do
    case Map.get(disc_numbers(file, run), Names.key(Names.peel_album(fields.album))) do
      nil -> fields
      number -> Map.put(fields, :catalog_number, number)
    end
  end

  # album key => the first disc's catalogue number, for the albums in `file`'s
  # folder whose discs carry numbers of their own.
  defp disc_numbers(file, run) do
    dir = album_folder(file.relative_path)

    Run.memo(run, {:disc_numbers, file.storage_root_id, dir}, fn ->
      from(f in folder_files(file.storage_root_id, dir))
      |> Repo.all()
      |> Enum.map(fn f ->
        (f.tags || %{})
        |> TagFields.extract()
        |> TagFields.apply_edits(Pending.edits(f.id))
        |> peel_album_catalog()
        |> peel_folder_catalog(f)
      end)
      |> Enum.filter(&(&1.album && &1.catalog_number))
      |> Enum.group_by(&Names.key(Names.peel_album(&1.album)))
      |> Enum.flat_map(fn {key, fields} ->
        case first_disc_number(fields) do
          nil -> []
          number -> [{key, number}]
        end
      end)
      |> Map.new()
    end)
  end

  defp first_disc_number(fields) do
    by_disc = Enum.group_by(fields, &(&1.disc_number || 1), &comparable(&1.catalog_number))

    one_each? = Enum.all?(by_disc, fn {_disc, numbers} -> length(Enum.uniq(numbers)) == 1 end)
    numbers = for {_disc, [n | _]} <- by_disc, do: n

    if map_size(by_disc) > 1 and one_each? and length(Enum.uniq(numbers)) == map_size(by_disc) do
      fields
      |> Enum.min_by(&(&1.disc_number || 1))
      |> Map.fetch!(:catalog_number)
    end
  end

  @lead_fields [
    :album,
    :year,
    :date,
    :release_mbid,
    :release_group_mbid,
    :discogs_master_id,
    :catalog_number,
    :barcode,
    :media
  ]

  # album key => the lead disc's values, for the albums in `file`'s folder
  # that are discs of another album there; empty when it is not a set.
  defp folder_sets(file, run) do
    dir = album_folder(file.relative_path)

    Run.memo(run, {:sets, file.storage_root_id, dir}, fn ->
      from(f in folder_files(file.storage_root_id, dir), select: {f.id, f.tags})
      |> Repo.all()
      |> Enum.map(fn {id, tags} ->
        (tags || %{})
        |> TagFields.extract()
        |> TagFields.apply_edits(Pending.edits(id))
        |> peel_album_catalog()
      end)
      |> Enum.filter(& &1.album)
      |> Enum.group_by(&Names.key(&1.album))
      |> disc_set(Path.basename(dir))
    end)
  end

  defp disc_set(albums, _folder) when map_size(albums) < 2, do: %{}

  defp disc_set(albums, folder) do
    discs =
      Map.new(albums, fn {key, files} ->
        {key, files |> Enum.map(&(&1.disc_number || 1)) |> MapSet.new()}
      end)

    artists =
      albums
      |> Map.values()
      |> List.flatten()
      |> Enum.map(&(&1.album_artist && Names.key(&1.album_artist)))
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()

    disjoint? =
      discs
      |> Map.values()
      |> Enum.reduce_while(MapSet.new(), fn set, seen ->
        if MapSet.disjoint?(set, seen), do: {:cont, MapSet.union(set, seen)}, else: {:halt, nil}
      end)
      |> Kernel.!=(nil)

    if length(artists) <= 1 and disjoint? do
      lead_set(albums, discs, folder)
    else
      %{}
    end
  end

  # The lead disc's values for every other album, only when the catalogue
  # number says they are one product: the lead names it (tag, or folder
  # name) and no other disc names a different one.
  defp lead_set(albums, discs, folder) do
    {lead_key, lead_files} =
      Enum.min_by(albums, fn {key, files} ->
        {Enum.all?(files, &is_nil(&1.release_mbid)), discs[key] |> Enum.min()}
      end)

    lead =
      (Enum.find(lead_files, & &1.release_mbid) || hd(lead_files)) |> Map.take(@lead_fields)

    catno = lead.catalog_number || folder_catalog(folder, lead.album)
    lead = Map.put(lead, :catalog_number, catno)

    others =
      for {key, files} <- albums, key != lead_key, f <- files, f.catalog_number, do: f

    if catno && Enum.all?(others, &(comparable(&1.catalog_number) == comparable(catno))),
      do: for({key, _} <- albums, key != lead_key, into: %{}, do: {key, lead}),
      else: %{}
  end

  defp folder_catalog(folder, album) do
    case Names.peel_catalog(folder) do
      {base, catno} when is_binary(catno) -> if album_matches_folder?(album, base), do: catno
      _ -> nil
    end
  end

  defp in_box(%{album: album} = fields, file) when is_binary(album) do
    case Cantella.BoxSets.key_for(file.relative_path, Names.key(album)) do
      nil -> fields
      key -> Map.put(fields, :box_key, key)
    end
  end

  defp in_box(fields, _file), do: fields

  # Files without an album tag get a Recording but no Track or Release.
  defp place(file, %{album: nil} = fields, artist, _run) do
    recording = recording!(fields, artist, file, own_recording(file))
    {nil, recording}
  end

  defp place(file, fields, artist, run) do
    album_artist = album_artist!(file, fields, artist, run)

    case better_copy_track(file, fields, album_artist) do
      # A better Copy of this Track decides its values; this file joins it.
      %Track{} = track -> {track, Repo.get!(Recording, track.recording_id)}
      nil -> place_values(file, fields, artist, album_artist, run)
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

  defp place_values(file, fields, artist, album_artist, run) do
    release = release!(fields, album_artist)

    Run.touch(run, release.id)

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

  defp album_artist!(file, fields, artist, run) do
    cond do
      various?(fields.album_artist) or (fields.compilation and is_nil(fields.album_artist)) ->
        various_artists!()

      fields.album_artist ->
        artist!(fields.album_artist, fields.album_artist_mbid, fields.album_artist_sort)

      fields.release_mbid ->
        artist

      true ->
        folder_artist!(file, fields, run) || artist
    end
  end

  defp various_artists!, do: artist!("Various Artists", @various_artists_mbid, nil)

  # Without an album artist tag, an album is credited to the artist on at
  # least half of its tracks: those in its folder (disc folders count as
  # one) with the same album and year. Ties go to the earlier track. With
  # no such artist it's by Various Artists. So one "feat." track doesn't
  # split an album, and FLAC and MP3 folders of it still group together.
  defp folder_artist!(file, fields, run) do
    credits =
      file
      |> album_folder_fields(run)
      |> Enum.filter(
        &(Names.key(&1.album) == Names.key(fields.album) and
            (is_map_key(fields, :folder_files) or &1.year == fields.year) and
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
          |> Enum.group_by(&Names.key(&1.artist))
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
  defp album_folder_fields(file, run) do
    dir = album_folder(file.relative_path)

    Run.memo(run, {:fields, file.storage_root_id, dir}, fn ->
      from(f in folder_files(file.storage_root_id, dir), select: f.tags)
      |> Repo.all()
      |> Enum.map(&TagFields.extract/1)
    end)
  end

  @doc false
  # The folder an album's files are in; disc folders count as one.
  def album_folder(relative_path) do
    dir = Path.dirname(relative_path)

    if dir != "." and Regex.match?(@disc_folder, Path.basename(dir)),
      do: Path.dirname(dir),
      else: dir
  end

  defp folder_files(storage_root_id, dir) do
    from f in AudioFile,
      where:
        f.storage_root_id == ^storage_root_id and is_nil(f.missing_since) and
          fragment("? ~* ?", f.relative_path, ^folder_pattern(dir))
  end

  # Files directly in `dir`, or in a disc folder inside it.
  defp folder_pattern(dir) do
    prefix = if dir == ".", do: "", else: Regex.escape(dir) <> "/"
    "^#{prefix}([^/]+|(cd|dis[ck]) *[0-9]+([^0-9a-z_][^/]*)?/[^/]+)$"
  end

  defp various?(nil), do: false
  defp various?(name), do: Names.key(name) in ["various artists", "various", "va"]

  @doc "The Artist of this name, made if there's none (#177: an artist in a split credit)."
  def artist_named!(name), do: artist!(name, nil, nil)

  # By MusicBrainz ID when known, adopting a same-named artist without one;
  # otherwise by name.
  defp artist!(name, mbid, sort_name) do
    name_key = Names.key(name)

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

    (existing || %Artist{})
    |> upsert!(changes)
    |> one_of_a_name!()
  end

  # An Artist with a MusicBrainz ID and one without, of the same name, are
  # one Artist: fold the one without into the one with.
  defp one_of_a_name!(artist) do
    same =
      Repo.all(from a in Artist, where: a.name_key == ^artist.name_key and a.id != ^artist.id)

    case {artist.musicbrainz_id, same} do
      {nil, [linked | _]} when not is_nil(linked.musicbrainz_id) ->
        ArtistMerge.merge!(linked.id, artist.id)

      {mbid, [_ | _]} when not is_nil(mbid) ->
        for plain <- same,
            is_nil(plain.musicbrainz_id),
            do: ArtistMerge.merge!(artist.id, plain.id)

        Repo.get!(Artist, artist.id)

      _ ->
        artist
    end
  end

  ## Releases and Tracks

  # Files sharing a MusicBrainz release ID are one Release, except albums
  # split from it (`split_shared_ids!/1`), keyed "mb:…|album:…".
  #
  # Without that ID, Releases with the same album artist, title and year are one Release,
  # unless their files carry differing Edition details (catalogue number,
  # barcode or media): then each edition is its own Release, keyed
  # "…|ed:…". A missing value never differs, so a file that says nothing
  # about its edition joins the plain Release, or the only edition there is.
  # In a box set each album folder is one album, whatever its tags' IDs say
  # (ADR-0016).
  defp grouping_key(%{box_key: key}, _album_artist), do: key

  # An album of mixed years stays on the Release its folder already has,
  # so a later song doesn't move it to another one.
  defp grouping_key(%{folder_files: ids} = fields, album_artist) do
    prefix = "tags:#{album_artist && album_artist.name_key}|#{Names.key(fields.album)}|"
    own = "#{prefix}#{fields.year}"

    held =
      Repo.all(
        from r in Release,
          join: t in Track,
          on: t.release_id == r.id,
          join: f in AudioFile,
          on: f.track_id == t.id,
          where: f.id in ^ids and fragment("starts_with(?, ?)", r.grouping_key, ^prefix),
          group_by: r.grouping_key,
          order_by: [desc: count(f.id), asc: r.grouping_key],
          select: r.grouping_key
      )

    Enum.find(held, &(&1 == own or String.starts_with?(&1, own <> "|ed:"))) ||
      List.first(held) || edition_key(own, edition(fields))
  end

  defp grouping_key(fields, album_artist) do
    if mbid = fields.release_mbid do
      own = fields.album && album_key(mbid, fields.album)

      if own && Repo.exists?(from r in Release, where: r.grouping_key == ^own),
        do: own,
        else: mb_key(mbid, fields.catalog_number)
    else
      base =
        "tags:#{album_artist && album_artist.name_key}|#{Names.key(fields.album)}|#{fields.year}"

      edition_key(base, edition(fields))
    end
  end

  # Two editions can carry one MusicBrainz release ID (a single disc and a
  # two-disc set, ripped from different pressings). When the Release holding
  # the ID names another catalogue number, this one is its own edition,
  # keyed "mb:…|ed:…". A file that names none joins the plain Release.
  defp mb_key(mbid, catno) do
    base = "mb:#{mbid}"
    held = Repo.one(from r in Release, where: r.grouping_key == ^base, select: r.catalog_number)

    if comparable(catno) && comparable(held) && comparable(catno) != comparable(held),
      do: "#{base}|ed:#{comparable(catno)}",
      else: base
  end

  defp album_key(mbid, album), do: "mb:#{mbid}|album:#{Names.key(album)}"

  @doc """
  Takes apart Releases that hold different albums under one MusicBrainz
  release ID, as a box set's rips can: two album names with differently
  titled tracks at the same disc and number. The album with the most files
  keeps the Release; each other one that clashes gets its own. Albums that
  never clash, like discs with their own names, stay together.
  """
  def split_shared_ids!(release_ids, run \\ nil) do
    from(r in Release,
      where: r.id in ^MapSet.to_list(release_ids) and like(r.grouping_key, "mb:%")
    )
    |> Repo.all()
    |> Enum.each(&split_shared_id!(&1, run))
  end

  defp split_shared_id!(%Release{grouping_key: "mb:" <> mbid} = release, run) do
    files =
      Repo.all(
        from f in AudioFile,
          join: t in Track,
          on: f.track_id == t.id,
          where: t.release_id == ^release.id and is_nil(f.missing_since),
          order_by: f.relative_path
      )
      |> Enum.map(&{&1, effective_fields(&1, run)})
      |> Enum.filter(fn {_file, fields} -> fields.release_mbid == mbid and fields.album end)

    albums = Enum.group_by(files, fn {_file, fields} -> Names.key(fields.album) end)

    case leaving(albums, Names.key(release.title)) do
      [] ->
        :ok

      leaving ->
        {:ok, _} =
          Repo.transact(fn ->
            lock_catalogue!()

            for album <- leaving do
              [{_file, fields} | _] = albums[album]
              key = album_key(mbid, fields.album)

              Repo.get_by(Release, grouping_key: key) ||
                upsert!(%Release{grouping_key: key}, %{
                  title: fields.album,
                  artist_id: release.artist_id,
                  musicbrainz_id: mbid
                })
            end

            {:ok, :done}
          end)

        # Those leaving go first, so the tracks left behind get their own
        # titles back.
        {gone, staying} =
          Enum.split_with(files, fn {_file, fields} -> Names.key(fields.album) in leaving end)

        Enum.each(gone ++ staying, fn {file, _fields} ->
          catalogue_file!(Repo.reload!(file), run)
        end)
    end
  end

  # The albums that must leave: taken largest first, each one that clashes
  # with an album already staying.
  defp leaving(albums, release_title) when map_size(albums) > 1 do
    slots =
      Map.new(albums, fn {album, files} ->
        {album,
         for {file, fields} <- files, fields.track_number, reduce: %{} do
           slots ->
             title = Names.key(track_title(fields, file))

             Map.update(
               slots,
               {fields.disc_number, fields.track_number},
               MapSet.new([title]),
               &MapSet.put(&1, title)
             )
         end}
      end)

    albums
    |> Enum.sort_by(fn {album, files} -> {-length(files), album != release_title, album} end)
    |> Enum.reduce({[], []}, fn {album, _files}, {staying, leaving} ->
      if Enum.any?(staying, &clash?(slots[&1], slots[album])),
        do: {staying, [album | leaving]},
        else: {[album | staying], leaving}
    end)
    |> elem(1)
  end

  defp leaving(_albums, _release_title), do: []

  defp clash?(a, b),
    do: Enum.any?(a, fn {slot, titles} -> b[slot] && MapSet.disjoint?(titles, b[slot]) end)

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

      # Own key when no compatible Release exists yet — including the first
      # file with Edition details — so differently numbered editions stay
      # separate Releases for the album overview.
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

  @doc false
  def releases_of(file_ids) do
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
  @doc false
  def gather!(release_ids, run \\ nil) do
    tags =
      Repo.all(
        from f in AudioFile,
          join: t in Track,
          on: f.track_id == t.id,
          where: t.release_id in ^MapSet.to_list(release_ids) and is_nil(f.missing_since),
          select: {t.release_id, f}
      )
      |> Enum.group_by(&elem(&1, 0), &effective_fields(elem(&1, 1), run))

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
      else: "#{fields.disc_number}:#{Names.key(track_title(fields, file))}"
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

    mbid = fields.recording_mbid || Cantella.AcoustID.recording_for(file)

    if mbid do
      existing = Repo.one(from r in Recording, where: r.musicbrainz_id == ^mbid)
      upsert!(existing || %Recording{musicbrainz_id: mbid}, changes)
    else
      upsert!(reusable || %Recording{}, changes)
    end
  end

  @doc false
  def rekey!(release, files, run \\ nil)
  def rekey!(_release, [], _run), do: :ok

  def rekey!(release, files, run) do
    {:ok, _} =
      Repo.transact(fn ->
        lock_catalogue!()

        keys =
          files
          |> Enum.map(fn file ->
            fields = effective_fields(file, run)

            if fields.album do
              artist =
                fields.artist && artist!(fields.artist, fields.artist_mbid, fields.artist_sort)

              Map.get(fields, :box_key) || own_split_key(release, fields) ||
                grouping_key(fields, album_artist!(file, fields, artist, run))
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

  # An album split from a shared release ID stays split under a new name.
  defp own_split_key(%Release{grouping_key: key}, %{release_mbid: mbid} = fields)
       when is_binary(mbid) do
    if String.starts_with?(key, "mb:#{mbid}|album:"), do: album_key(mbid, fields.album)
  end

  defp own_split_key(_release, _fields), do: nil

  defp upsert!(struct, changes) do
    struct |> Ecto.Changeset.change(changes) |> Repo.insert_or_update!()
  end
end
