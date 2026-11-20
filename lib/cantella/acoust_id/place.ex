defmodule Cantella.AcoustID.Place do
  @moduledoc false
  # Place an unplaced Audio File on a MusicBrainz release the Editor chose
  # from AcoustID's list. Tags go through a Tag Change (ADR-0009); the
  # catalogue sees them via Pending edits so a Release is made before or
  # as the write lands. Never creates a Release from a sure match alone.
  #
  # File↔track assign uses `Cantella.Matching`, the same seam as Import.

  import Ecto.Query

  alias Cantella.{Authorization, Matching, MusicBrainz, Repo, Tagging}
  alias Cantella.Accounts.Scope
  alias Cantella.AcoustID.Fingerprint
  alias Cantella.Catalogue.Placer
  alias Cantella.Library.AudioFile
  alias Cantella.Tagging.Pending

  @release_inc "labels+release-groups+media+artist-credits+url-rels+recordings+recording-level-rels+work-rels+artist-rels+isrcs"

  @doc false
  def place(%Scope{} = scope, fingerprint_id, release_mbid) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         true <- MusicBrainz.configured?() || {:error, :musicbrainz_off},
         %Fingerprint{outcome: :identified} = print <-
           Repo.get(Fingerprint, fingerprint_id) || {:error, :not_found},
         true <-
           Enum.any?(print.releases || [], &(&1["id"] == release_mbid)) || {:error, :not_found},
         %AudioFile{} = file <- unplaced_file(print.audio_hash) || {:error, :already_placed},
         {:ok, mb_release} <- MusicBrainz.get("/release/#{release_mbid}", inc: @release_inc),
         %{track: track, values: values} <-
           match(mb_release, print.recording_mbid) || {:error, :no_track},
         wanted = wanted(values, track, print),
         %{} = entry <- entry(file, wanted) || {:error, :nothing_to_write} do
      plan =
        [entry]
        |> Tagging.split_writable()
        |> Map.put(:discard, [])

      {:ok, change} =
        Tagging.record_change(scope, plan,
          kind: :identify,
          summary: "#{values["album"]}: placed from AcoustID",
          release_id: nil,
          label: values["album"] || "Identify",
          details: %{
            "fingerprint_id" => print.id,
            "release_mbid" => release_mbid,
            "recording_mbid" => print.recording_mbid
          }
        )

      # Pending edits apply at once, so Placer can make the Release even
      # before the write finishes (or when the format can't be written).
      catalogue_now!(file)
      Cantella.AcoustID.broadcast()
      {:ok, change}
    else
      nil -> {:error, :not_found}
      %Fingerprint{} -> {:error, :not_found}
      {:error, _} = error -> error
      error -> error
    end
  end

  defp unplaced_file(nil), do: nil

  defp unplaced_file(audio_hash) do
    Repo.one(
      from f in AudioFile,
        where: f.audio_hash == ^audio_hash and is_nil(f.missing_since) and is_nil(f.track_id),
        order_by: [asc: f.first_seen_at],
        limit: 1
    )
  end

  defp catalogue_now!(file) do
    file =
      file
      |> Ecto.Changeset.change(catalogued_at: nil)
      |> Repo.update!()

    Pending.preloaded(fn -> Placer.catalogue_file!(file) end)
  end

  # Match the recording onto the edition via shared Matching, then pull
  # Picard-complete release and track facts for the Tag Change.
  defp match(release, recording_mbid) do
    files = [%{"recording_id" => recording_mbid, "tags" => %{}, "duration_ms" => nil}]

    case Enum.find(Matching.assign(Matching.tracks(release), files), &(&1["file"] == 0)) do
      nil ->
        nil

      track ->
        facts = MusicBrainz.facts(release)
        details = MusicBrainz.details(release)
        extras = track_facts(facts, track, recording_mbid)

        %{
          values: release_values(facts, details),
          track:
            Map.merge(track, %{
              "artist" => track["artist"] || facts["album_artist"],
              "composer" => extras["composer"],
              "isrc" => extras["isrc"],
              "artist_sort" => extras["artist_sort"],
              "release_track_mbid" => extras["release_track_mbid"],
              "artist_mbid" => extras["artist_mbid"]
            })
        }
    end
  end

  defp track_facts(facts, track, recording_mbid) do
    Enum.find(facts["tracks"] || [], fn t ->
      t["recording_mbid"] == recording_mbid or
        (t["disc"] == track["disc"] and t["number"] == track["number"])
    end) || %{}
  end

  defp release_values(facts, details) do
    %{
      "album" => facts["album"],
      "album_artist" => facts["album_artist"],
      "album_artist_sort" => facts["album_artist_sort"],
      "date" => facts["date"],
      "original_date" => facts["original_date"],
      "release_type" => facts["release_type"],
      "release_status" => facts["release_status"],
      "language" => facts["language"],
      "script" => facts["script"],
      "label" => facts["label"],
      "catalog_number" => facts["catalog_number"],
      "barcode" => facts["barcode"],
      "media" => facts["media"],
      "country" => facts["country"],
      "release_mbid" => facts["release_mbid"],
      "release_group_mbid" => facts["release_group_mbid"],
      "album_artist_mbid" => facts["album_artist_mbid"],
      "discogs_release_id" => details["discogs_release_id"],
      "compilation" => facts["compilation"]
    }
    |> Map.reject(fn {_field, value} -> value in [nil, ""] end)
  end

  defp wanted(values, track, print) do
    %{
      album: values["album"],
      album_artist: values["album_artist"],
      album_artist_sort: values["album_artist_sort"],
      date: values["date"],
      original_date: values["original_date"],
      release_type: values["release_type"],
      release_status: values["release_status"],
      language: values["language"],
      script: values["script"],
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
      artist_sort: track["artist_sort"],
      composer: track["composer"],
      isrc: track["isrc"],
      track: {track["number"], track["track_total"]},
      disc: {track["disc"], track["disc_total"]},
      recording_mbid: track["recording_id"],
      release_track_mbid: track["release_track_mbid"],
      artist_mbid: track["artist_mbid"],
      acoustid_id: print.acoustid_id
    }
    |> Map.reject(fn {_field, value} -> is_nil(value) end)
  end

  defp entry(file, wanted) do
    current = Tagging.file_values(file)

    changed =
      for {field, value} <- wanted,
          not Tagging.same_value?(value, current[field]),
          into: %{},
          do: {field, value}

    if changed != %{}, do: Tagging.build_entry(file, current, changed)
  end
end
