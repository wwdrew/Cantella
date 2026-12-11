defmodule Cantella.RipLogs.Placement do
  @moduledoc """
  Which disc a log describes (#22, decision 2, amended), by what's in it,
  never by its name. A log's table of contents gives each track's length
  in sectors, and a CD sector is exactly 588 samples, so a disc fits when
  its files have those exact lengths, track for track. When gaps were
  handled differently (prepended rather than appended), only the disc's
  whole length matches; that fits too, less surely. The file names the
  log records break a tie between discs of the same lengths. An enhanced
  CD's data track, last in the table of contents, isn't audio, so the
  table is also tried without it. A first track starting some sectors in
  may hold the gap before it, so it's also tried from sector 0.

  A whole-disc rip (one file) fits the file as long as the whole disc,
  or, once split along its cue sheet, the files each as long as a track:
  the log's one checksum then covers those files joined in order, and
  each file is given its place, so other rips can be asked about it.
  """

  @samples_per_sector 588

  @doc """
  Places a parsed log session on one of `discs`, each `%{disc, tracks:
  [%{number, files: [%{id, name, samples}]}]}` in order. Returns the
  session, its tracks given the "audio_file_ids" they describe, with
  the disc, or nil and why it wasn't placed.
  """
  def place(session, discs) do
    tocs = tocs(session["toc"] || [])

    result =
      if session["range"],
        do: place_image(session, discs, tocs),
        else: place_tracks(session, discs, tocs)

    case result do
      {:ok, disc, session} -> %{session: session, disc: disc, unplaced: nil}
      {:error, why} -> %{session: session, disc: nil, unplaced: why}
    end
  end

  defp tocs([]), do: []

  defp tocs(toc) do
    tocs = if match?([_], toc), do: [toc], else: [toc, Enum.drop(toc, -1)]
    Enum.uniq(tocs ++ Enum.map(tocs, &with_gap/1))
  end

  # A disc's first track can start a few sectors in, with a short gap
  # before it that some rippers keep in the first track's file.
  defp with_gap([%{"start" => start} = first | rest]) when is_integer(start) and start > 0,
    do: [%{first | "start" => 0} | rest]

  defp with_gap(toc), do: toc

  defp lengths(toc), do: Enum.map(toc, &((&1["end"] - &1["start"] + 1) * @samples_per_sector))

  defp place_tracks(_session, _discs, []), do: {:error, "It has no table of contents"}

  defp place_tracks(session, discs, tocs) do
    fits =
      for disc <- discs, toc <- tocs, how = fit(disc, lengths(toc)), do: {disc, toc, how}

    best =
      case Enum.filter(fits, &(elem(&1, 2) == :exact)) do
        [] -> fits
        exact -> exact
      end
      |> Enum.uniq_by(fn {disc, _, _} -> disc.disc end)

    case pick(best, session) do
      {:ok, {disc, toc, how}} -> {:ok, disc.disc, annotate(session, disc, toc, how)}
      {:error, :none} -> {:error, none(discs)}
      {:error, :tie} -> {:error, "It fits more than one disc here"}
    end
  end

  # :exact when every track's file is the length the log gives; :total
  # when only the disc's length matches.
  defp fit(%{tracks: tracks}, lengths) when length(tracks) == length(lengths) do
    cond do
      Enum.zip(tracks, lengths)
      |> Enum.all?(fn {t, len} -> Enum.any?(t.files, &(&1.samples == len)) end) ->
        :exact

      Enum.sum(Enum.map(tracks, &first_samples/1)) == Enum.sum(lengths) ->
        :total

      true ->
        nil
    end
  end

  defp fit(_disc, _lengths), do: nil

  defp first_samples(track), do: Enum.find_value(track.files, & &1.samples) || 0

  defp pick([], _session), do: {:error, :none}
  defp pick([one], _session), do: {:ok, one}

  defp pick(several, session) do
    names = session["tracks"] |> Enum.map(&stem(&1["filename"])) |> MapSet.new()

    scored =
      Enum.map(several, fn {disc, _, _} = fit ->
        disc_names = for t <- disc.tracks, f <- t.files, into: MapSet.new(), do: stem(f.name)
        {fit, MapSet.size(MapSet.intersection(names, disc_names))}
      end)

    top = scored |> Enum.map(&elem(&1, 1)) |> Enum.max()

    case Enum.filter(scored, &(elem(&1, 1) == top)) do
      [{fit, n}] when n > 0 -> {:ok, fit}
      _ -> {:error, :tie}
    end
  end

  defp stem(nil), do: nil
  defp stem(name), do: name |> Path.rootname() |> String.downcase()

  defp none(discs) do
    if discs != [] and
         Enum.all?(discs, fn d ->
           Enum.all?(d.tracks, fn t -> Enum.all?(t.files, &is_nil(&1.samples)) end)
         end),
       do: "Its files' exact lengths couldn't be read",
       else: "It doesn't match any disc here"
  end

  # Each log track given the files of the disc track at its place in the
  # table of contents.
  defp annotate(session, disc, toc, how) do
    positions = toc |> Enum.with_index() |> Map.new(fn {entry, i} -> {entry["track"], i} end)
    lengths = lengths(toc)

    tracks =
      for track <- session["tracks"] do
        position = positions[track["number"]]

        ids =
          with i when is_integer(i) <- positions[track["number"]],
               %{files: files} <- Enum.at(disc.tracks, i) do
            files
            |> Enum.filter(&(how == :total or &1.samples == Enum.at(lengths, i)))
            |> Enum.map(& &1.id)
          else
            _ -> []
          end

        track
        |> Map.put("audio_file_ids", ids)
        |> Map.put("position", position && position + 1)
      end

    session
    |> Map.put("tracks", tracks)
    |> Map.put("audio_tracks", length(toc))
  end

  defp place_image(_session, _discs, []), do: {:error, "It has no table of contents"}

  # Split along its cue sheet first: files each as long as a track are
  # surer than one file as long as some reading of the table.
  defp place_image(session, discs, tocs) do
    case place_split(session, discs, tocs) do
      {:ok, _, _} = placed -> placed
      _ -> place_whole(session, discs, tocs)
    end
  end

  defp place_whole(session, discs, tocs) do
    totals = Enum.map(tocs, &total/1)

    fits =
      for disc <- discs, t <- disc.tracks, f <- t.files, f.samples in totals, do: {disc.disc, f}

    name = stem(get_in(session, ["image", "filename"]))

    chosen =
      case fits do
        [one] ->
          {:ok, one}

        [] ->
          {:error, none(discs)}

        several ->
          case Enum.filter(several, fn {_, f} -> stem(f.name) == name end) do
            [one] -> {:ok, one}
            _ -> {:error, "It fits more than one file here"}
          end
      end

    case chosen do
      {:ok, {disc, file}} ->
        image = Map.put(session["image"] || %{}, "audio_file_ids", [file.id])
        audio_tracks = Enum.find(tocs, &(total(&1) == file.samples)) |> length()
        {:ok, disc, session |> Map.put("image", image) |> Map.put("audio_tracks", audio_tracks)}

      error ->
        error
    end
  end

  # A whole-disc rip split into a file per track: each file exactly as
  # long as its track.
  defp place_split(session, discs, tocs) do
    fits =
      for disc <- discs,
          length(disc.tracks) > 1,
          toc <- tocs,
          fit(disc, lengths(toc)) == :exact,
          do: {disc, toc}

    case Enum.uniq_by(fits, fn {disc, _} -> disc.disc end) do
      [{disc, toc}] ->
        ids =
          for {track, len} <- Enum.zip(disc.tracks, lengths(toc)),
              do: Enum.find(track.files, &(&1.samples == len)).id

        tracks =
          for {{entry, id}, i} <- Enum.with_index(Enum.zip(toc, ids), 1),
              do: %{"number" => entry["track"], "position" => i, "audio_file_ids" => [id]}

        image = Map.put(session["image"] || %{}, "audio_file_ids", ids)

        {:ok, disc.disc,
         session
         |> Map.put("image", image)
         |> Map.put("tracks", tracks)
         |> Map.put("audio_tracks", length(toc))}

      [] ->
        {:error, none(discs)}

      _ ->
        {:error, "It fits more than one disc here"}
    end
  end

  defp total(toc), do: (List.last(toc)["end"] - hd(toc)["start"] + 1) * @samples_per_sector
end
