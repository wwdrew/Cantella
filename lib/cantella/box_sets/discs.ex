defmodule Cantella.BoxSets.Discs do
  @moduledoc """
  Which of a matched box's discs each boxed album holds, told by their track
  timings: the same number of tracks, each within a couple of seconds. An
  album's own disc numbers needn't be the box's, as when the box's fifth
  disc is the first of an album inside it.
  """

  import Ecto.Query

  alias Cantella.Repo
  alias Cantella.Catalogue.Track
  alias Cantella.Library.AudioFile

  # How far a track's length may be from the listed one.
  @slack_ms 2_000

  @doc """
  For `[{release_id, box}]`: release id => the box's listed tracks of the
  discs that release holds, renumbered to the release's own discs. Releases
  with no disc recognised are left out.
  """
  def tracks([]), do: %{}

  def tracks(boxed) do
    mine = lengths(Enum.map(boxed, &elem(&1, 0)))

    for {id, box} <- boxed,
        listed = by_disc(box),
        found =
          Enum.flat_map(mine[id] || %{}, fn {disc, lengths} ->
            case closest(listed, lengths) do
              nil -> []
              tracks -> Enum.map(tracks, &Map.put(&1, "disc", disc))
            end
          end),
        found != [],
        into: %{},
        do: {id, found}
  end

  # release id => disc => its tracks' lengths, in track order.
  defp lengths(release_ids) do
    Repo.all(
      from f in AudioFile,
        join: t in Track,
        on: f.track_id == t.id,
        where: t.release_id in ^release_ids and is_nil(f.missing_since),
        distinct: t.id,
        order_by: [t.id, f.relative_path],
        select: {t.release_id, t.disc_number, t.track_number, f.duration_ms}
    )
    |> Enum.group_by(&elem(&1, 0))
    |> Map.new(fn {id, tracks} ->
      discs =
        tracks
        |> Enum.group_by(&elem(&1, 1), fn {_, _, number, ms} -> {number, ms} end)
        |> Map.new(fn {disc, tracks} ->
          {disc, tracks |> Enum.sort() |> Enum.map(&elem(&1, 1))}
        end)

      {id, discs}
    end)
  end

  defp by_disc(%{facts: %{"tracks" => tracks}}) do
    tracks
    |> Enum.group_by(&(&1["disc"] || 1))
    |> Enum.sort()
    |> Enum.map(fn {_disc, tracks} -> Enum.sort_by(tracks, & &1["number"]) end)
  end

  defp by_disc(_box), do: []

  # The listed disc nearest these lengths, if any is near enough. One track
  # alone says too little to go on.
  defp closest(listed, lengths) when length(lengths) > 1 do
    listed
    |> Enum.filter(&(length(&1) == length(lengths)))
    |> Enum.flat_map(fn tracks ->
      gaps =
        Enum.zip_with(tracks, lengths, fn
          %{"duration_ms" => theirs}, ours when is_integer(theirs) and is_integer(ours) ->
            abs(theirs - ours)

          _, _ ->
            nil
        end)

      if Enum.all?(gaps, &(&1 != nil and &1 <= @slack_ms)),
        do: [{Enum.sum(gaps), tracks}],
        else: []
    end)
    |> Enum.min_by(&elem(&1, 0), fn -> {nil, nil} end)
    |> elem(1)
  end

  defp closest(_listed, _lengths), do: nil
end
