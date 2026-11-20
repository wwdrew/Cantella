defmodule Cantella.Editions.Mapping do
  @moduledoc false
  # How a Release's files line up with an edition Candidate, for the
  # picker preview. Prefer AcoustID: a Track matches when its identified
  # recording sits on the Candidate's MusicBrainz release.

  import Ecto.Query

  alias Cantella.Repo
  alias Cantella.AcoustID.Fingerprint
  alias Cantella.Catalogue.Track
  alias Cantella.Editions.Candidate
  alias Cantella.Library.AudioFile

  @doc """
  How the Release's present Tracks map onto `candidate`: `%{matched,
  total, rows}`. Each row is `%{track, path, by_sound, place}` where
  `place` is `{disc, number}` when AcoustID put the recording on this
  edition.
  """
  def preview(release_id, %Candidate{} = candidate) do
    rows =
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
          place: place
        }
      end)

    %{
      matched: Enum.count(rows, & &1.by_sound),
      total: length(rows),
      rows: rows
    }
  end
end
