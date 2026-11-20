defmodule Cantella.Acquisition.Import.Check do
  @moduledoc false
  # Reading and matching a finished Download (Import step 1).

  alias Cantella.{AcoustID, MusicBrainz, Repo}
  alias Cantella.Acquisition
  alias Cantella.Acquisition.{Download, DownloadClient}
  alias Cantella.Acquisition.Import.{Place, State}
  alias Cantella.Catalogue.TagFields
  alias Cantella.Library.AudioFile

  @tolerance_ms 5_000
  @various_artists "89ad4ac3-39f7-470e-963a-56509c546377"
  @release_inc "labels+release-groups+media+artist-credits+url-rels+recordings+recording-level-rels+work-rels+artist-rels+isrcs"

  @doc """
  Reads and matches a finished Download's files, then places a sure
  match; anything else waits for an Editor with what's wrong. `release`
  forces one MusicBrainz release (an Editor's choice of edition).
  """
  def check(%Download{} = download, opts \\ []) do
    download =
      State.set(download, status: :checking, problems: [], local_path: local_path(download))

    Acquisition.broadcast()

    try do
      case read(download) do
        {:error, problem} ->
          State.wait(download, [problem], [], nil)

        {:ok, files} ->
          {match, problems} = match(download, files, opts[:release])
          problems = problems ++ fake_lossless(files)

          if problems == [] and match do
            download |> State.set(files: stored(files), match: match) |> Place.place(:match)
          else
            State.wait(download, problems, files, match)
          end
      end
    rescue
      # Never left Checking: what went wrong waits for an Editor.
      exception ->
        State.wait(download, ["Checking stopped: #{Exception.message(exception)}"], [], nil)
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

  defp audio_paths(path),
    do: path |> State.all_paths() |> Enum.filter(&AudioFile.format_for/1)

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
end
