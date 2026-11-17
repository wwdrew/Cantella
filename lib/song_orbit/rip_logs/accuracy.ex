defmodule SongOrbit.RipLogs.Accuracy do
  @moduledoc """
  Whether other people's rips agree with a file (#22, decision 5): its
  checksums now, against what AccurateRip and CTDB said of its disc.

    * `:accurate`: either database has a submission matching it; the
      confidence is how many rips agreed, the best of its submissions.
    * `:disagrees`: a database knows the pressing, but no submission
      matches, so even the original rip may have been off.
    * `:not_found`: neither database knows the pressing. Not a problem.
    * nil: nothing to go on yet (not looked up, or not checked).
  """

  @ctdb_stride 5880

  @doc """
  One track's answer from each database, and the verdict: `%{verdict,
  accuraterip, ctdb}`, where each database's is a confidence, or
  `:disagrees`, `:not_found`, `:unavailable` or `:off`.
  """
  def track(computed, position, audio_tracks, lookup)

  def track(%{"ar_v1" => _} = computed, position, audio_tracks, %{} = lookup)
      when is_integer(position) do
    ar = accuraterip(lookup.accuraterip, computed, position)
    ctdb = ctdb(lookup.ctdb, computed, position, audio_tracks)
    %{verdict: verdict(ar, ctdb), accuraterip: ar, ctdb: ctdb}
  end

  def track(_computed, _position, _audio_tracks, _lookup),
    do: %{verdict: nil, accuraterip: nil, ctdb: nil}

  defp accuraterip(%{"status" => "found", "submissions" => submissions}, computed, position) do
    ours = [computed["ar_v1"], computed["ar_v2"]]

    submissions
    |> Enum.map(&Enum.at(&1, position - 1))
    |> Enum.filter(&((&1 && &1["crc"] in ours) and &1["confidence"] > 0))
    |> best()
  end

  defp accuraterip(answer, _computed, _position), do: status(answer)

  defp ctdb(%{"status" => "found", "entries" => entries}, computed, position, audio_tracks) do
    entries
    |> Enum.filter(&(&1["stride"] == @ctdb_stride and length(&1["track_crcs"]) == audio_tracks))
    |> case do
      # Entries for this disc, but none CTDB's way this SongOrbit computes.
      [] ->
        :not_found

      comparable ->
        comparable
        |> Enum.filter(&(Enum.at(&1["track_crcs"], position - 1) == computed["ctdb_crc"]))
        |> best()
    end
  end

  defp ctdb(answer, _computed, _position, _audio_tracks), do: status(answer)

  defp best([]), do: :disagrees
  defp best(matching), do: matching |> Enum.map(& &1["confidence"]) |> Enum.max()

  defp status(%{"status" => status}) when status in ~w(not_found unavailable off),
    do: String.to_existing_atom(status)

  defp status(_answer), do: nil

  defp verdict(ar, ctdb) do
    cond do
      is_integer(ar) or is_integer(ctdb) -> :accurate
      :disagrees in [ar, ctdb] -> :disagrees
      ar == :not_found and ctdb in [:not_found, :off] -> :not_found
      ctdb == :not_found and ar == :off -> :not_found
      true -> nil
    end
  end
end
