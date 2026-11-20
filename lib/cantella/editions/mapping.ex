defmodule Cantella.Editions.Mapping do
  @moduledoc false
  # How a Release's files line up with an edition Candidate, for the
  # picker preview. Prefer AcoustID when the Candidate shares recordings;
  # otherwise match Discogs (or other) tracklist titles by disc and number.

  import Ecto.Query

  alias Cantella.Repo
  alias Cantella.AcoustID.Fingerprint
  alias Cantella.Catalogue.Track
  alias Cantella.Editions.Candidate
  alias Cantella.Library.AudioFile

  @doc """
  How the Release's present Tracks map onto `candidate`: `%{matched,
  total, rows, kind}`. Each row is `%{track, path, by_sound, place,
  theirs_title}`. `kind` is `:recordings` or `:tracklist`.
  """
  def preview(release_id, %Candidate{} = candidate) do
    if "recordings" in candidate.agrees do
      recordings_preview(release_id, candidate)
    else
      tracklist_preview(release_id, candidate)
    end
  end

  defp recordings_preview(release_id, candidate) do
    rows =
      library_tracks(release_id)
      |> Enum.map(fn {track, path, print} ->
        on_edition =
          print &&
            Enum.find(print.releases || [], &(&1["id"] == candidate.external_id))

        place =
          case on_edition && List.first(on_edition["positions"] || []) do
            [disc, number] -> {disc, number}
            _ -> nil
          end

        %{
          track: track,
          path: path,
          by_sound: on_edition != nil,
          place: place,
          theirs_title: nil
        }
      end)

    %{
      matched: Enum.count(rows, & &1.by_sound),
      total: length(rows),
      rows: rows,
      kind: :recordings
    }
  end

  defp tracklist_preview(release_id, candidate) do
    theirs = candidate.tracklist || []

    by_place =
      Map.new(theirs, fn t ->
        {{t["disc"] || 1, t["number"]}, t}
      end)

    rows =
      library_tracks(release_id)
      |> Enum.map(fn {track, path, _print} ->
        match = by_place[{track.disc_number || 1, track.track_number}]
        theirs_title = match && (match["title"] || match[:title])

        same? =
          is_binary(theirs_title) and is_binary(track.title) and
            title_key(track.title) == title_key(theirs_title)

        %{
          track: track,
          path: path,
          by_sound: same?,
          place:
            if(match,
              do: {match["disc"] || 1, match["number"]},
              else: nil
            ),
          theirs_title: theirs_title
        }
      end)

    %{matched: Enum.count(rows, & &1.by_sound), total: length(rows), rows: rows, kind: :tracklist}
  end

  defp library_tracks(release_id) do
    Repo.all(
      from t in Track,
        join: f in AudioFile,
        on: f.track_id == t.id,
        left_join: p in Fingerprint,
        on: p.audio_hash == f.audio_hash and p.outcome == :identified,
        where: t.release_id == ^release_id and is_nil(f.missing_since),
        order_by: [t.disc_number, t.track_number, t.position_key, f.relative_path],
        select: {t, f.relative_path, p}
    )
    |> Enum.uniq_by(fn {t, _path, _print} -> t.id end)
  end

  defp title_key(nil), do: nil

  defp title_key(title),
    do: title |> String.downcase() |> String.replace(~r/[^\p{L}\p{N}]/u, "")
end
