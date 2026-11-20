defmodule Cantella.AcoustID.Place do
  @moduledoc false
  # Place an unplaced Audio File on a MusicBrainz release the Editor chose
  # from AcoustID's list. Tags go through a Tag Change (ADR-0009); the
  # catalogue sees them via Pending edits so a Release is made before or
  # as the write lands. Never creates a Release from a sure match alone.
  #
  # File↔track assign uses `Cantella.Matching`; tag edits use
  # `MusicBrainz.tag_values/1` and `tagging_edits/3`, same as Import.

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
         wanted = MusicBrainz.tagging_edits(values, track, acoustid_id: print.acoustid_id),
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
    files = [%{"recording_id" => recording_mbid, "tags" => %{}, "duration_ms" => nil}]
    facts = MusicBrainz.facts(release)

    case Enum.find(
           Matching.assign(Matching.tracks(release), files) |> MusicBrainz.enrich_tracks(facts),
           &(&1["file"] == 0)
         ) do
      nil ->
        nil

      track ->
        %{
          values: MusicBrainz.tag_values(release),
          track: Map.put(track, "artist", track["artist"] || facts["album_artist"])
        }
    end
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
