defmodule SongOrbit.FileFacts do
  @moduledoc """
  Everything SongOrbit knows about one Audio File, gathered for its page
  (#102): which Track it is and that Track's other files, its Recording,
  what AcoustID made of its audio, its rip verdict and what other rips
  say, the Copies made from it, and its Release's links to MusicBrainz,
  Discogs and the User's Discogs collection. `attention` lists what's
  wrong, each with where to fix it.
  """

  import Ecto.Query

  alias SongOrbit.{Catalogue, Discogs, MusicBrainz, Repo, RipLogs}
  alias SongOrbit.Accounts.Scope
  alias SongOrbit.AcoustID.Fingerprint
  alias SongOrbit.Catalogue.Recording
  alias SongOrbit.Conversion.Upkeep
  alias SongOrbit.Library.{AudioFile, FileType}

  def for_file(%Scope{} = scope, %AudioFile{} = file) do
    track = Catalogue.track_for(file)
    recording = recording(file)
    fingerprint = fingerprint(file)
    rip = RipLogs.verification(file.id)
    accuracy = rip && RipLogs.file_accuracy(rip)
    copy_of = Upkeep.copy_of(file.id)
    copies = Upkeep.copies() |> Enum.filter(&(&1.original && &1.original.id == file.id))
    release_id = track && track.release_id

    facts = %{
      track: track,
      other_files: other_files(file),
      recording: recording,
      fingerprint: fingerprint,
      acoustid: acoustid_agreement(fingerprint, recording),
      isrc: isrc(file.tags),
      rip: rip,
      rip_accuracy: accuracy,
      copy_of: copy_of,
      copies: copies,
      musicbrainz: release_id && MusicBrainz.linked("release", release_id),
      discogs: release_id && Discogs.linked("release", release_id),
      collection: if(release_id, do: Discogs.Collection.for_release(scope, release_id), else: [])
    }

    Map.put(facts, :attention, attention(facts))
  end

  # The Track's other present files, best first.
  defp other_files(%AudioFile{track_id: nil}), do: []

  defp other_files(%AudioFile{track_id: track_id, id: id}) do
    Repo.all(
      from f in AudioFile,
        where: f.track_id == ^track_id and f.id != ^id and is_nil(f.missing_since),
        preload: :storage_root
    )
    |> FileType.best_first()
  end

  defp recording(%AudioFile{recording_id: nil, track_id: nil}), do: nil

  defp recording(%AudioFile{recording_id: id}) when not is_nil(id), do: Repo.get(Recording, id)

  defp recording(%AudioFile{track_id: track_id}) do
    Repo.one(
      from r in Recording,
        join: t in SongOrbit.Catalogue.Track,
        on: t.recording_id == r.id,
        where: t.id == ^track_id
    )
  end

  defp fingerprint(%AudioFile{audio_hash: nil}), do: nil

  defp fingerprint(%AudioFile{audio_hash: hash}),
    do: Repo.one(from p in Fingerprint, where: p.audio_hash == ^hash, limit: 1)

  # Whether AcoustID's sure answer is the Recording the catalogue has.
  defp acoustid_agreement(%Fingerprint{outcome: :identified, recording_mbid: mbid}, %Recording{
         musicbrainz_id: ours
       })
       when is_binary(mbid) and is_binary(ours),
       do: if(mbid == ours, do: :agrees, else: :disagrees)

  defp acoustid_agreement(_fingerprint, _recording), do: nil

  # ISRC, under whichever key the tag format stores it.
  defp isrc(tags) do
    Enum.find_value(tags || %{}, fn {key, values} ->
      if String.downcase(key) in ["isrc", "tsrc"] or
           String.ends_with?(String.downcase(key), ":isrc"),
         do: values |> List.wrap() |> Enum.join(", ")
    end)
  end

  defp attention(facts) do
    [
      facts.rip && facts.rip.verdict == :mismatch &&
        {"Its audio differs from its rip log: bit rot, a bad copy, or an edit since.",
         "/releases/rips"},
      match?(%{verdict: :disagrees}, facts.rip_accuracy) &&
        {"AccurateRip or CTDB knows its disc, but no one else's rip agrees with it.",
         "/releases/rips"},
      facts.acoustid == :disagrees && facts.track &&
        {"AcoustID identifies its audio as a different recording from the catalogue's.",
         "/releases/#{facts.track.release_id}"},
      facts.copy_of && facts.copy_of.state in [:tags, :audio] &&
        {"It's a Copy that's out of date with its original.", "/conversions/copies"},
      Enum.any?(facts.copies, &(&1.state in [:tags, :audio])) &&
        {"Copies made from it are out of date.", "/conversions/copies"}
    ]
    |> Enum.filter(& &1)
  end
end
