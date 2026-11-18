defmodule Cantella.Acquisition.Import do
  @moduledoc """
  Importing a finished Download (#120, decision 8), as Lidarr's import
  checks do, plus Cantella's own:

    1. **Check.** Each audio file is read where it downloaded (tags,
       length) and fingerprinted; AcoustID names its MusicBrainz
       recording. The MusicBrainz releases holding those recordings are
       compared with the files: track count, which recording is each
       track, and lengths. A sure match is one where every track is one
       of the files by its sound, lengths are within a few seconds, and
       it's what was wanted.
    2. **Place.** A sure match (or an Editor's choice) is copied
       (torrents, which keep seeding) or moved (Usenet, Soulseek) into the Import
       Storage Root at the paths its Naming Pattern gives, with the
       folder's logs, cue sheets and images, and the root is scanned.
    3. **Tag.** Once Cantella has read the files (so each has its
       Baseline, as it downloaded), the edition's values are written as
       one Tag Change, which can be undone like any other.
    4. **Finish.** Its cover and ReplayGain, through their usual Artwork
       Change and Tag Change.

  Anything less than a sure match waits for an Editor, like Lidarr's
  Manual Import. The downloaded files themselves are never changed.
  """

  import Ecto.Query

  alias Cantella.{AcoustID, Authorization, MusicBrainz, Naming, Repo, Settings, Tagging}
  alias Cantella.Accounts.{Scope, User}
  alias Cantella.Acquisition
  alias Cantella.Acquisition.{Download, DownloadClient, Worker}
  alias Cantella.Catalogue.{Artist, Release, TagFields, Track}
  alias Cantella.Library
  alias Cantella.Library.{AudioFile, StorageRoot}

  # How far a file's length may be from its track's on the edition.
  @tolerance_ms 5_000
  # Other files kept with an album, as Lidarr's "Import Extra Files" does.
  @extras ~w(.log .cue .accurip .jpg .jpeg .png .gif .webp .pdf .txt .m3u .m3u8 .md5 .ffp)
  @various_artists "89ad4ac3-39f7-470e-963a-56509c546377"
  @release_inc "labels+release-groups+media+artist-credits+url-rels+recordings"

  ## Settings

  @kinds ~w(lossless lossy)

  @doc """
  The Storage Root a `kind` of import (`"lossless"` or `"lossy"`) goes
  into (#132, decision 13): the Artist's own library for it, else the
  library's, else the first writable root that holds it. A root holds
  what it's set to, or either for "any". Nil when none fits.
  """
  def root(kind, artist_id \\ nil) when kind in @kinds do
    roots = Repo.all(from r in StorageRoot, where: is_nil(r.detached_at), order_by: r.name)
    own = artist_id && Repo.get(Cantella.Acquisition.ArtistSetting, artist_id)
    fits = &(holds?(&1, kind) and writable?(&1))

    [own && Map.get(own, :"#{kind}_root_id"), Settings.get("import_#{kind}_root_id")]
    |> Enum.find_value(fn id -> id && Enum.find(roots, &(&1.id == id and fits.(&1))) end)
    |> Kernel.||(Enum.find(roots, fits))
  end

  @doc "Whether a Storage Root may hold a kind of audio."
  def holds?(%StorageRoot{holds: "any"}, _kind), do: true
  def holds?(%StorageRoot{holds: holds}, kind), do: holds == kind

  @doc "Whether Cantella can write to a Storage Root's folder."
  def writable?(%StorageRoot{path: path}) do
    match?({:ok, %File.Stat{type: :directory, access: :read_write}}, File.stat(path))
  end

  @doc "Sets the library's Lossless or Lossy library; nil for the first that fits."
  def set_root(%Scope{} = scope, kind, root_id) when kind in @kinds do
    with :ok <- Authorization.authorize(scope, :manage_settings) do
      case root_id && root_id != "" && Repo.get(StorageRoot, root_id) do
        falsy when falsy in [nil, false] ->
          Settings.put("import_#{kind}_root_id", nil)

        %StorageRoot{detached_at: nil} = root ->
          if holds?(root, kind) and writable?(root),
            do: Settings.put("import_#{kind}_root_id", root_id),
            else: {:error, :invalid}

        _ ->
          {:error, :invalid}
      end
    end
  end

  @doc """
  What a download's audio is, by its files: `"lossless"` (FLAC, ALAC),
  `"lossy"`, or `:mixed`.
  """
  def kind(files) do
    case files |> Enum.map(&lossless?/1) |> Enum.uniq() do
      [true] -> "lossless"
      [false] -> "lossy"
      _ -> :mixed
    end
  end

  defp lossless?(%{"format" => "flac"}), do: true
  defp lossless?(%{"format" => "m4a", "bit_depth" => depth}) when is_integer(depth), do: true
  defp lossless?(_file), do: false

  @doc "Whether downloads are taken out of their client once done with, as Lidarr's Remove does."
  def remove_when_done?, do: Settings.get("acquisition_remove_completed", true) != false

  def set_remove_when_done(%Scope{} = scope, on) when is_boolean(on) do
    with :ok <- Authorization.authorize(scope, :manage_settings),
         do: Settings.put("acquisition_remove_completed", on)
  end

  ## 1. Checking

  @doc """
  Reads and matches a finished Download's files, then places a sure
  match; anything else waits for an Editor with what's wrong. `release`
  forces one MusicBrainz release (an Editor's choice of edition).
  """
  def check(%Download{} = download, opts \\ []) do
    download = set(download, status: :checking, problems: [], local_path: local_path(download))
    Acquisition.broadcast()

    try do
      case read(download) do
        {:error, problem} ->
          wait(download, [problem], [], nil)

        {:ok, files} ->
          {match, problems} = match(download, files, opts[:release])
          problems = problems ++ fake_lossless(files)

          if problems == [] and match do
            download |> set(files: stored(files), match: match) |> place(:match)
          else
            wait(download, problems, files, match)
          end
      end
    rescue
      # Never left Checking: what went wrong waits for an Editor.
      exception ->
        wait(download, ["Checking stopped: #{Exception.message(exception)}"], [], nil)
    end
  end

  # Where Cantella sees the files now, through the client's Remote Path
  # Mappings as they are: a mapping fixed after the download finished
  # applies when it's checked again.
  defp local_path(%Download{remote_path: remote} = download) when is_binary(remote) do
    case Repo.preload(download, :download_client, force: true).download_client do
      %DownloadClient{} = client -> DownloadClient.local_path(client, remote)
      nil -> download.local_path
    end
  end

  defp local_path(download), do: download.local_path

  defp wait(download, problems, files, match) do
    download
    |> set(status: :waiting, problems: problems, files: stored(files), match: match)
    |> tap(fn _ -> Acquisition.broadcast() end)
  end

  # Lossless files that look made from lossy audio (#123): never imported
  # without an Editor saying so.
  defp fake_lossless(files) do
    ffmpeg = Cantella.Conversion.ffmpeg_path()

    suspects =
      for file <- files,
          file["format"] == "flac" or (file["format"] == "m4a" and file["bit_depth"]),
          problem = Cantella.Acquisition.Spectrum.problem(ffmpeg, file["path"]),
          do: problem

    case suspects do
      [] ->
        []

      [problem | _] ->
        [
          "#{length(suspects)} of #{length(files)} files look like they were made from lossy audio: their sound #{problem}."
        ]
    end
  end

  # What's kept of each file: not the releases its recording is on.
  defp stored(files), do: Enum.map(files, &Map.delete(&1, "releases"))

  @doc false
  # Every audio file in the download, read: `{:ok, files}` sorted by path,
  # or `{:error, problem}`.
  def read(%Download{local_path: path}) do
    cond do
      is_nil(path) ->
        {:error, "The Download Client didn't say where its files are."}

      not File.exists?(path) ->
        {:error,
         "Cantella can't see #{path}. If the Download Client's folders are mounted somewhere else here, add a Remote Path Mapping in Settings → Acquisition, then check again."}

      true ->
        case audio_paths(path) do
          [] -> {:error, "There are no audio files in it."}
          paths -> {:ok, Enum.map(paths, &read_file/1)}
        end
    end
  end

  # Every file under `path` (or `path` itself), sorted. Walked rather than
  # globbed: download folders are full of brackets, which globs read.
  defp all_paths(path) do
    if File.dir?(path) do
      path
      |> File.ls!()
      |> Enum.reject(&String.starts_with?(&1, "."))
      |> Enum.flat_map(&all_paths(Path.join(path, &1)))
      |> Enum.sort()
    else
      if File.regular?(path), do: [path], else: []
    end
  end

  defp audio_paths(path), do: path |> all_paths() |> Enum.filter(&AudioFile.format_for/1)

  defp read_file(path) do
    probe =
      case Cantella.Media.FFprobe.probe(path) do
        {:ok, info} -> info
        {:error, _} -> %{}
      end

    tags =
      case Cantella.Media.Mutagen.read(path) do
        {:ok, %{tags: tags}} -> tags || %{}
        {:error, _} -> %{}
      end

    values = TagFields.extract(tags)

    %{
      "path" => path,
      "format" => to_string(AudioFile.format_for(path)),
      "duration_ms" => probe[:duration_ms],
      "bitrate" => probe[:bitrate],
      "bit_depth" => probe[:bit_depth],
      "sample_rate" => probe[:sample_rate],
      "tags" => %{
        "album" => values.album,
        "album_artist" => values.album_artist,
        "artist" => values.artist,
        "title" => values.title,
        "track" => values.track_number,
        "disc" => values.disc_number,
        "date" => values.date,
        "original_date" => values.original_date,
        "genre" => List.first(values.genre || [])
      }
    }
    |> Map.merge(identify(path))
  end

  # Its MusicBrainz recording, by its sound, and the releases holding it.
  defp identify(path) do
    with key when is_binary(key) <- AcoustID.key(),
         {:ok, %{duration: duration, fingerprint: fingerprint}} <-
           fingerprinter().fingerprint(path),
         {:ok, answer} <- AcoustID.Client.lookup(key, duration, fingerprint),
         %{outcome: :identified} = outcome <- AcoustID.outcome(answer) do
      %{
        "recording_id" => outcome.recording_mbid,
        "acoustid_id" => outcome.acoustid_id,
        "releases" => Enum.map(outcome.releases, & &1["id"])
      }
    else
      _ -> %{"recording_id" => nil, "acoustid_id" => nil, "releases" => []}
    end
  end

  defp fingerprinter do
    Application.get_env(:cantella, :acquisition, [])[:fingerprinter] ||
      Application.fetch_env!(:cantella, :acoustid)[:fingerprinter]
  end

  ## Matching

  @doc false
  # The MusicBrainz release these files are, and what stops it being a
  # sure match: `{match | nil, problems}`. The release is `forced`, or
  # the best of those their recordings are on.
  def match(download, files, forced \\ nil) do
    cond do
      not MusicBrainz.configured?() ->
        {nil, ["MusicBrainz isn't connected, so the files can't be matched to an edition."]}

      true ->
        ids = if forced, do: [forced], else: candidates(download, files)

        evaluated =
          for id <- ids,
              {:ok, release} <- [MusicBrainz.get("/release/#{id}", inc: @release_inc)],
              do: evaluate(release, files, download)

        case Enum.min_by(evaluated, &{length(&1.problems), -&1.matched}, fn -> nil end) do
          nil when forced ->
            {nil, ["MusicBrainz has no release #{forced}."]}

          nil ->
            {nil, [unidentified(files) || "MusicBrainz has no release these files are on."]}

          best ->
            {best.match, best.problems}
        end
    end
  end

  # The releases the most files' recordings are on, a few at most; the
  # wanted edition first when it's a MusicBrainz release.
  defp candidates(download, files) do
    edition =
      if download.target_source == "musicbrainz" and download.edition_id,
        do: [download.edition_id],
        else: []

    counted =
      files
      |> Enum.flat_map(&Enum.uniq(&1["releases"] || []))
      |> Enum.frequencies()
      |> Enum.sort_by(fn {_id, count} -> -count end)
      |> Enum.map(&elem(&1, 0))

    Enum.uniq(edition ++ counted) |> Enum.take(5)
  end

  defp unidentified(files) do
    case Enum.count(files, &is_nil(&1["recording_id"])) do
      0 ->
        nil

      n ->
        if AcoustID.configured?(),
          do: "#{n} of #{length(files)} files weren't identified by their sound.",
          else: "AcoustID isn't connected, so the files can't be identified by their sound."
    end
  end

  defp evaluate(release, files, download) do
    tracks = tracks(release)
    indexed = Enum.with_index(files)

    # Each track gets the file with its recording, or failing that the
    # one its tags put there.
    {assigned, _used} =
      Enum.map_reduce(tracks, MapSet.new(), fn track, used ->
        by_sound =
          Enum.find(indexed, fn {file, i} ->
            not MapSet.member?(used, i) and file["recording_id"] == track["recording_id"]
          end)

        by_tags =
          Enum.find(indexed, fn {file, i} ->
            not MapSet.member?(used, i) and is_nil(file["recording_id"]) and
              file["tags"]["track"] == track["number"] and
              (file["tags"]["disc"] || 1) == track["disc"]
          end)

        case by_sound || by_tags do
          {file, i} ->
            {Map.merge(track, %{
               "file" => i,
               "by_sound" => by_sound != nil,
               "duration_ms" => file["duration_ms"]
             }), MapSet.put(used, i)}

          nil ->
            {Map.put(track, "file", nil), used}
        end
      end)

    used = assigned |> Enum.map(& &1["file"]) |> Enum.reject(&is_nil/1)
    extra = for {file, i} <- indexed, i not in used, do: file

    problems =
      [
        unidentified(files),
        if(length(files) != length(tracks),
          do: "It has #{length(files)} audio files; this edition has #{length(tracks)} tracks."
        )
      ] ++
        for(t <- assigned, is_nil(t["file"]), do: "#{track_name(t)} isn't in it.") ++
        for(file <- extra, do: "#{Path.basename(file["path"])} isn't on this edition.") ++
        for(t <- assigned, t["file"], problem = length_problem(t), do: problem) ++
        [target_problem(release, download)]

    match = %{
      "release_id" => release["id"],
      "title" => release["title"],
      "artist" => credit(release["artist-credit"]),
      "release_group_id" => get_in(release, ["release-group", "id"]),
      "summary" => summary(release),
      "values" => values(release),
      "tracks" => Enum.map(assigned, &Map.drop(&1, ["by_sound", "duration_ms"]))
    }

    %{
      match: match,
      problems: problems |> Enum.reject(&is_nil/1) |> Enum.uniq(),
      matched: Enum.count(assigned, & &1["by_sound"])
    }
  end

  defp track_name(track) do
    number =
      if track["disc_total"] > 1,
        do: "#{track["disc"]}-#{track["number"]}",
        else: "#{track["number"]}"

    "Track #{number}, “#{track["title"]}”,"
  end

  defp length_problem(%{"length_ms" => length, "duration_ms" => duration} = track)
       when is_integer(length) and is_integer(duration) do
    difference = duration - length

    if abs(difference) > @tolerance_ms do
      seconds = div(abs(difference), 1000)
      way = if difference > 0, do: "longer", else: "shorter"

      "#{track_name(track) |> String.trim_trailing(",")} is #{seconds} s #{way} than on this edition."
    end
  end

  defp length_problem(_track), do: nil

  # Whether it's the album (and edition) that was wanted.
  defp target_problem(_release, %Download{target_title: nil}), do: nil

  defp target_problem(release, download) do
    group = release["release-group"] || %{}

    album? =
      case download.target_source do
        "musicbrainz" when download.target_type == "release-group" ->
          group["id"] == download.target_id

        _ ->
          key(download.target_title) in [key(group["title"]), key(release["title"])]
      end

    cond do
      not album? ->
        "It's #{release["title"]} by #{credit(release["artist-credit"])}, not #{download.target_title}."

      download.edition_id && not edition?(release, download) ->
        "It may not be the edition you wanted (#{download.edition_title})."

      true ->
        nil
    end
  end

  defp edition?(release, %{target_source: "musicbrainz", edition_id: id}), do: release["id"] == id

  defp edition?(release, download) do
    facts = MusicBrainz.facts(release)

    MusicBrainz.details(release)["discogs_release_id"] == download.edition_id or
      (is_binary(facts["catalog_number"]) and is_binary(download.edition_title) and
         String.contains?(key(download.edition_title), key(facts["catalog_number"])))
  end

  defp key(nil), do: ""
  defp key(text), do: Cantella.Catalogue.key(text)

  defp tracks(release) do
    media = release["media"] || []

    for medium <- media, track <- medium["tracks"] || [] do
      %{
        "disc" => medium["position"] || 1,
        "disc_total" => length(media),
        "number" => track["position"],
        "track_total" => length(medium["tracks"] || []),
        "title" => track["title"],
        "artist" => credit(track["artist-credit"]) || credit(release["artist-credit"]),
        "length_ms" => track["length"] || get_in(track, ["recording", "length"]),
        "recording_id" => get_in(track, ["recording", "id"])
      }
    end
  end

  defp credit(nil), do: nil
  defp credit([]), do: nil

  defp credit(credits),
    do:
      Enum.map_join(
        credits,
        &((&1["name"] || get_in(&1, ["artist", "name"])) <> (&1["joinphrase"] || ""))
      )

  defp summary(release) do
    facts = MusicBrainz.facts(release)

    [
      facts["date"],
      facts["media"],
      [facts["label"], facts["catalog_number"]] |> Enum.reject(&is_nil/1) |> Enum.join(" "),
      facts["country"]
    ]
    |> Enum.reject(&(&1 in [nil, ""]))
    |> Enum.join(" · ")
  end

  # The release-level tag values the edition gives, by Tagging field.
  defp values(release) do
    facts = MusicBrainz.facts(release)
    details = MusicBrainz.details(release)

    %{
      "album" => facts["album"],
      "album_artist" => facts["album_artist"],
      "date" => facts["date"],
      "original_date" => get_in(release, ["release-group", "first-release-date"]),
      "label" => facts["label"],
      "catalog_number" => facts["catalog_number"],
      "barcode" => facts["barcode"],
      "media" => facts["media"],
      "country" => facts["country"],
      "release_mbid" => facts["release_mbid"],
      "release_group_mbid" => facts["release_group_mbid"],
      "album_artist_mbid" => facts["album_artist_mbid"],
      "discogs_release_id" => details["discogs_release_id"],
      "compilation" => facts["album_artist_mbid"] == @various_artists
    }
    |> Map.reject(fn {_field, value} -> value in [nil, ""] end)
  end

  ## 2. Placing

  @doc """
  Copies or moves the files into the Import Storage Root and scans it.
  `:match` names them from the matched edition, `:as_is` from their own
  tags. Nothing is overwritten: if a file's path is taken, nothing is
  placed and the Download waits with the reason.
  """
  def place(%Download{} = download, mode) when mode in [:match, :as_is] do
    with {:kind, kind} when kind != :mixed <- {:kind, kind(download.files)},
         {:root, %StorageRoot{} = root} <- {:root, root(kind, download.artist_id)},
         {:ok, plan} <- plan(download, root, mode) do
      download = Repo.preload(download, :download_client, force: true)

      placed =
        Enum.map(plan.files, fn {file, dest} ->
          transfer!(download, file["path"], Path.join(root.path, dest))
          Map.put(file, "dest", dest)
        end)

      for {source, dest} <- plan.extras,
          do: transfer!(download, source, Path.join(root.path, dest))

      download =
        set(download,
          status: :importing,
          files: placed,
          match: if(mode == :match, do: download.match),
          problems: [],
          storage_root_id: root.id
        )

      if download.protocol != "torrent", do: clear(download)
      Library.queue_scan(root)
      Acquisition.broadcast()
      download
    else
      {:kind, :mixed} ->
        wait(
          download,
          [
            "It has both lossless and lossy files, which belong in different libraries. Import them separately."
          ],
          download.files,
          download.match
        )

      {:root, nil} ->
        name = kind_name(kind(download.files))

        wait(
          download,
          [
            "There's no #{name} library Cantella can write to. Set a Storage Root to hold #{name} audio, or Any, in Storage Roots."
          ],
          download.files,
          download.match
        )

      {:error, problem} ->
        wait(download, [problem], download.files, download.match)
    end
  end

  defp kind_name("lossless"), do: "Lossless"
  defp kind_name("lossy"), do: "Lossy"

  defp plan(download, root, mode) do
    {:ok, nodes} = Cantella.Naming.Pattern.parse(Naming.pattern_for(root))
    tracks = (download.match || %{})["tracks"] || []

    files =
      download.files
      |> Enum.with_index()
      |> Enum.map(fn {file, i} ->
        track = Enum.find(tracks, &(&1["file"] == i))

        vars =
          if mode == :match and track,
            do: match_vars(download.match, track, file),
            else: own_vars(file)

        {file, Naming.path(nodes, vars, Path.extname(file["path"]) |> String.downcase())}
      end)

    cond do
      mode == :match and
          Enum.any?(download.files |> Enum.with_index(), fn {_, i} ->
            not Enum.any?(tracks, &(&1["file"] == i))
          end) ->
        {:error,
         "Not every file has a track on the edition, so it can't be imported with it. Import it as it is instead."}

      error =
          Enum.find_value(files, fn {_file, result} ->
            match?({:error, _}, result) && elem(result, 1)
          end) ->
        {:error, error <> "."}

      true ->
        files = Enum.map(files, fn {file, {:ok, dest}} -> {file, dest} end)
        dests = Enum.map(files, &elem(&1, 1))

        cond do
          length(Enum.uniq(dests)) < length(dests) ->
            {:error, "The Naming Pattern gives two files the same name."}

          taken = Enum.find(dests, &File.exists?(Path.join(root.path, &1))) ->
            {:error, "#{taken} is already in #{root.name}, and nothing is ever overwritten."}

          true ->
            {:ok, %{files: files, extras: extras(download, files)}}
        end
    end
  end

  # The download's other files, into the folder its first audio file goes
  # to, unless one of the same name is there.
  defp extras(download, [{_file, first} | _]) do
    folder = Path.dirname(first)

    download.local_path
    |> all_paths()
    |> Enum.filter(&(String.downcase(Path.extname(&1)) in @extras))
    |> Enum.uniq_by(&Path.basename/1)
    |> Enum.map(&{&1, Path.join(folder, Path.basename(&1))})
  end

  # Picard's variables for a file on the matched edition, as `Naming`
  # gives them for a catalogued one, from a Release built only in memory.
  defp match_vars(match, track, file) do
    values = match["values"]
    album_artist = %Artist{name: values["album_artist"]}

    tracks =
      for t <- match["tracks"] do
        %Track{
          title: t["title"],
          disc_number: t["disc"],
          track_number: t["number"],
          artist: %Artist{name: t["artist"]},
          artist_id: t["artist"]
        }
      end

    release = %Release{
      title: values["album"],
      date: values["date"],
      compilation: values["compilation"] == true,
      musicbrainz_id: values["release_mbid"],
      artist: album_artist,
      tracks: tracks
    }

    this =
      Enum.find(tracks, &(&1.disc_number == track["disc"] and &1.track_number == track["number"]))

    vars(release, this, file, values)
  end

  defp own_vars(file) do
    tags = file["tags"]
    album_artist = %Artist{name: tags["album_artist"] || tags["artist"] || "Unknown artist"}

    track = %Track{
      title: tags["title"] || Path.basename(file["path"], Path.extname(file["path"])),
      disc_number: tags["disc"] || 1,
      track_number: tags["track"],
      artist: %Artist{name: tags["artist"] || album_artist.name}
    }

    release = %Release{
      title: tags["album"] || "Unknown album",
      date: tags["date"],
      artist: album_artist,
      tracks: [track]
    }

    vars(release, track, file, tags)
  end

  defp vars(release, track, file, values) do
    audio_file = %AudioFile{
      relative_path: Path.basename(file["path"]),
      format: AudioFile.format_for(file["path"]),
      bitrate: file["bitrate"],
      bit_depth: file["bit_depth"],
      sample_rate: file["sample_rate"],
      duration_ms: file["duration_ms"],
      tags: %{}
    }

    # Nothing is waiting to be written to a file not in the library yet.
    Process.put(:pending_edits, %{})

    try do
      release
      |> Naming.variables(track, audio_file)
      |> Map.merge(%{
        "originaldate" => values["original_date"],
        "originalyear" => values["original_date"] && String.slice(values["original_date"], 0, 4),
        "genre" => values["genre"]
      })
    after
      Process.delete(:pending_edits)
    end
  end

  # Torrents are copied, so they keep seeding; Usenet and Soulseek
  # downloads, with nothing to seed, are moved.
  # Written under a hidden name first, so a Scan never reads half a file.
  defp transfer!(download, source, dest) do
    File.mkdir_p!(Path.dirname(dest))

    partial =
      Path.join(Path.dirname(dest), ".cantella-import-#{download.id}-#{Path.basename(dest)}")

    if download.protocol != "torrent" and File.rename(source, partial) == :ok do
      :ok
    else
      File.cp!(source, partial)
      if download.protocol != "torrent", do: File.rm(source)
    end

    File.rename!(partial, dest)
  end

  ## 3. Tagging, once scanned

  @doc """
  Moves on every Import whose files Cantella has now catalogued: writes
  the edition's values as a Tag Change, then queues finishing it.
  """
  def continue do
    for download <-
          Repo.all(from d in Download, where: d.status == :importing and is_nil(d.tag_change_id)) do
      continue(download)
    end

    :ok
  end

  defp continue(download) do
    dests = Enum.map(download.files, & &1["dest"])

    files =
      Repo.all(
        from f in AudioFile,
          where:
            f.storage_root_id == ^download.storage_root_id and f.relative_path in ^dests and
              is_nil(f.missing_since) and not is_nil(f.track_id)
      )

    cond do
      length(files) < length(dests) ->
        :waiting

      is_nil(download.match) ->
        set(download, release_id: release_of(files))
        queue_finish(download)

      true ->
        case scope(download) do
          {:ok, scope} -> tag(download, files, scope)
          {:error, problem} -> wait(download, [problem], download.files, download.match)
        end
    end
  end

  defp tag(download, files, scope) do
    by_dest = Map.new(files, &{&1.relative_path, &1})
    match = download.match
    values = match["values"]

    entries =
      for {file, i} <- Enum.with_index(download.files),
          audio_file = by_dest[file["dest"]],
          track = Enum.find(match["tracks"], &(&1["file"] == i)),
          entry = entry(audio_file, wanted(values, track, file)),
          do: entry

    title = values["album"] || match["title"]

    plan =
      entries
      |> Tagging.split_writable()
      |> Map.put(:discard, [])

    {:ok, change} =
      Tagging.record_change(scope, plan,
        kind: :import,
        summary: "#{title}: tagged as imported from MusicBrainz",
        release_id: release_of(files),
        label: title,
        details: %{"download_id" => download.id, "release_mbid" => match["release_id"]}
      )

    download = set(download, tag_change_id: change.id, release_id: release_of(files))
    queue_finish(download)
  end

  defp wanted(values, track, file) do
    %{
      album: values["album"],
      album_artist: values["album_artist"],
      date: values["date"],
      original_date: values["original_date"],
      label: values["label"],
      catalog_number: values["catalog_number"],
      barcode: values["barcode"],
      media: values["media"],
      country: values["country"],
      release_mbid: values["release_mbid"],
      release_group_mbid: values["release_group_mbid"],
      album_artist_mbid: values["album_artist_mbid"],
      discogs_release_id: values["discogs_release_id"],
      compilation: values["compilation"],
      title: track["title"],
      artist: track["artist"],
      track: {track["number"], track["track_total"]},
      disc: {track["disc"], track["disc_total"]},
      recording_mbid: track["recording_id"],
      acoustid_id: file["acoustid_id"]
    }
    |> Map.reject(fn {_field, value} -> is_nil(value) end)
  end

  defp entry(audio_file, wanted) do
    current = Tagging.file_values(audio_file)

    changed =
      for {field, value} <- wanted,
          not Tagging.same_value?(value, current[field]),
          into: %{},
          do: {field, value}

    if changed != %{}, do: Tagging.build_entry(audio_file, current, changed)
  end

  defp release_of(files) do
    files
    |> Enum.map(& &1.track_id)
    |> then(&Repo.all(from t in Track, where: t.id in ^&1, select: t.release_id))
    |> Enum.frequencies()
    |> Enum.max_by(&elem(&1, 1), fn -> {nil, 0} end)
    |> elem(0)
  end

  # Who the import's writes are made as: whoever decided it, else whoever
  # grabbed it.
  defp scope(download) do
    download = Repo.preload(download, [:decided_by, :grabbed_by], force: true)

    case download.decided_by || download.grabbed_by do
      %User{} = user ->
        scope = Scope.for_user(user)

        if Authorization.can?(scope, :edit_library),
          do: {:ok, scope},
          else:
            {:error, "#{user.username} can no longer change the library, so it can't be tagged."}

      nil ->
        {:error, "Whoever grabbed it is no longer a User, so it can't be tagged."}
    end
  end

  defp queue_finish(download),
    do: Oban.insert(Worker.new(%{"task" => "finish_import", "download_id" => download.id}))

  ## 4. Finishing

  @doc """
  Once the import's Tag Change is written: links the Release to its
  MusicBrainz release, fixes its cover and writes its ReplayGain, each
  as its usual change, then marks the Download imported. `{:snooze, s}`
  while the Tag Change is still being written.
  """
  def finish(%Download{status: :importing} = download) do
    change =
      download.tag_change_id && Repo.get(Cantella.Tagging.TagChange, download.tag_change_id)

    if change && change.status != :completed do
      {:snooze, 15}
    else
      release_id = current_release(download) || download.release_id

      with id when is_binary(id) <- release_id,
           {:ok, scope} <- scope(download) do
        if download.match,
          do: MusicBrainz.perform(%{"task" => "link_release", "release_id" => id})

        if download.uncatalogued_kind,
          do:
            Cantella.Catalogue.Uncatalogued.mark(
              scope,
              id,
              download.uncatalogued_kind,
              "Downloaded: #{download.title}"
            )

        cover(scope, id)
        replaygain(scope, id)
      end

      download =
        set(download, status: :imported, imported_at: DateTime.utc_now(), release_id: release_id)

      Cantella.Acquisition.Upgrades.after_import(download)
      Acquisition.broadcast()
      :ok
    end
  end

  def finish(_download), do: :ok

  # The Release the imported files are on now, after tagging.
  defp current_release(download) do
    dests = Enum.map(download.files, & &1["dest"])

    from(f in AudioFile,
      where: f.storage_root_id == ^download.storage_root_id and f.relative_path in ^dests
    )
    |> Repo.all()
    |> release_of()
  end

  defp cover(scope, release_id) do
    Cantella.Artwork.check(release_id)
    Cantella.Artwork.Sources.refresh(release_id)
    Cantella.Artwork.Fix.apply(scope, release_id)
  rescue
    _ -> :error
  end

  defp replaygain(scope, release_id) do
    if Cantella.ReplayGain.enabled?() do
      Cantella.ReplayGain.measure(release_id)
      Cantella.ReplayGain.write(scope, [release_id])
    end
  rescue
    _ -> :error
  end

  ## Editors' choices

  @doc "Imports a waiting Download with the edition it was matched to, despite what's wrong."
  def accept(%Scope{} = scope, %Download{status: :waiting, match: %{}} = download) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      {:ok, download |> set(decided_by_id: scope.user.id) |> place(:match)}
    end
  end

  @doc """
  Imports a waiting Download as it is: named from its own tags, not
  tagged. With an `uncatalogued` kind (#122), its Release is marked an
  Uncatalogued Release of that kind once imported.
  """
  def as_is(
        %Scope{} = scope,
        %Download{status: :waiting, files: [_ | _]} = download,
        uncatalogued \\ nil
      ) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      kind =
        if uncatalogued in Enum.map(Cantella.Catalogue.Uncatalogued.kinds(), &elem(&1, 0)),
          do: uncatalogued

      {:ok,
       download
       |> set(decided_by_id: scope.user.id, uncatalogued_kind: kind)
       |> place(:as_is)}
    end
  end

  @doc """
  Checks a waiting Download again, against a MusicBrainz release when
  one's given, as a job. One stuck Checking can be checked again too.
  """
  def recheck(%Scope{} = scope, %Download{status: status} = download, release \\ nil)
      when status in [:waiting, :completed, :checking] do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      case release && mbid(release) do
        :error ->
          {:error, "Give a MusicBrainz release's address or ID."}

        id ->
          download = set(download, decided_by_id: scope.user.id, status: :checking, problems: [])
          {:ok, _job} = Acquisition.queue_import(download, id)
          Acquisition.broadcast()
          {:ok, download}
      end
    end
  end

  defp mbid(text) do
    case Regex.run(
           ~r/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/,
           String.downcase(text)
         ) do
      [id] -> id
      nil -> :error
    end
  end

  @doc """
  Ignores a waiting Download: nothing is imported, and it's given up on
  as a failed one is (#123): on the Blocklist, out of its client, and
  searched for again when it was Wanted.
  """
  def ignore(%Scope{} = scope, %Download{status: :waiting} = download) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      {:ok,
       Cantella.Acquisition.Failures.fail(download, "Ignored by #{scope.user.username}",
         status: :ignored,
         user_id: scope.user.id
       )}
    end
  end

  ## Clearing the client

  @doc """
  Takes a finished-with Download out of its client, when that's switched
  on: a Usenet job or Soulseek transfer as soon as it's moved in, a
  torrent once its client has stopped it after reaching its seeding goal.
  """
  def clear(%Download{cleared_at: nil} = download) do
    download = Repo.preload(download, :download_client)

    with true <- remove_when_done?(),
         %DownloadClient{} = client <- download.download_client,
         :ok <-
           Cantella.Acquisition.Client.module(client.kind).remove(client, download.client_ref) do
      set(download, cleared_at: DateTime.utc_now())
    else
      _ -> download
    end
  end

  def clear(download), do: download

  defp set(download, changes), do: download |> Ecto.Changeset.change(changes) |> Repo.update!()
end
