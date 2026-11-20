defmodule Cantella.AcoustID.Place do
  @moduledoc false
  # Place an unplaced Audio File on a MusicBrainz release the Editor chose
  # from AcoustID's list. Tags go through a Tag Change (ADR-0009); the
  # catalogue sees them via Pending edits so a Release is made before or
  # as the write lands. Never creates a Release from a sure match alone.

  import Ecto.Query

  alias Cantella.{Authorization, MusicBrainz, Repo, Tagging}
  alias Cantella.Accounts.Scope
  alias Cantella.AcoustID.Fingerprint
  alias Cantella.Catalogue.Placer
  alias Cantella.Library.AudioFile
  alias Cantella.Tagging.Pending

  @release_inc "labels+release-groups+media+artist-credits+url-rels+recordings+recording-level-rels+work-rels+artist-rels+isrcs"
  @various_artists "89ad4ac3-39f7-470e-963a-56509c546377"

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

  defp match(release, recording_mbid) do
    media = release["media"] || []
    disc_total = length(media)
    facts = MusicBrainz.facts(release)
    details = MusicBrainz.details(release)

    Enum.find_value(media, fn medium ->
      tracks = medium["tracks"] || []

      Enum.find_value(tracks, fn track ->
        if get_in(track, ["recording", "id"]) == recording_mbid do
          %{
            values: release_values(facts, details),
            track: %{
              "title" => track["title"],
              "artist" => credit(track["artist-credit"]) || facts["album_artist"],
              "number" => track["position"],
              "track_total" => length(tracks),
              "disc" => medium["position"] || 1,
              "disc_total" => disc_total,
              "recording_id" => recording_mbid
            }
          }
        end
      end)
    end)
  end

  defp release_values(facts, details) do
    %{
      "album" => facts["album"],
      "album_artist" => facts["album_artist"],
      "album_artist_sort" => facts["album_artist_sort"],
      "date" => facts["date"],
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

  defp wanted(values, track, print) do
    %{
      album: values["album"],
      album_artist: values["album_artist"],
      album_artist_sort: values["album_artist_sort"],
      date: values["date"],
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

  defp credit(nil), do: nil
  defp credit([]), do: nil

  defp credit(credits),
    do:
      Enum.map_join(
        credits,
        &((&1["name"] || get_in(&1, ["artist", "name"])) <> (&1["joinphrase"] || ""))
      )
end
