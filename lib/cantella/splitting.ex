defmodule Cantella.Splitting do
  @moduledoc """
  Splitting a disc ripped as one audio file with a cue sheet into its
  tracks, losslessly, and proving it: each new track's AccurateRip and
  CTDB checksums can be computed and compared with what the ripper's log
  or the databases say.

  A track runs from its `INDEX 01` to the next track's, the way AccurateRip
  and CTDB take a disc's table of contents, so a gap before a track
  stays at the end of the one before it ("appended to previous track").
  Cuts are made at exact samples, in one pass over the image. Cue sheets
  this doesn't handle yet (a hidden track before track 1, several files,
  data tracks, non-CD audio) are refused with why, never guessed at.
  """

  alias Cantella.Conversion
  alias Cantella.Media.FFprobe
  alias Cantella.RipLogs.{Checksums, Verifier}

  # A cue sheet's frame is 1/75 s: 588 samples of 44.1 kHz audio.
  @frame 588

  @type track :: %{
          number: pos_integer(),
          title: String.t() | nil,
          performer: String.t() | nil,
          start: non_neg_integer()
        }

  @doc """
  Reads a cue sheet: `{:ok, %{file, tracks, tags}}`, where `tags` are its
  disc-wide `title`, `performer`, `date`, `genre`; or `{:error, why}`.
  """
  def parse_cue(text) when is_binary(text) do
    lines =
      text
      |> String.replace_prefix("﻿", "")
      |> String.split(~r/\r?\n/)
      |> Enum.map(&String.trim/1)

    state =
      Enum.reduce(lines, %{files: [], tracks: [], disc: %{}, current: nil}, &line/2)

    state = close(state)

    cond do
      length(state.files) != 1 ->
        {:error, "its cue sheet names #{length(state.files)} audio files, not one"}

      state.tracks == [] ->
        {:error, "its cue sheet has no tracks"}

      Enum.any?(state.tracks, &(&1.type != "AUDIO")) ->
        {:error, "its cue sheet has a data track"}

      Enum.any?(state.tracks, &is_nil(&1.start)) ->
        {:error, "a track in its cue sheet has no INDEX 01"}

      true ->
        {:ok,
         %{
           file: hd(state.files),
           tracks: state.tracks |> Enum.reverse() |> Enum.map(&Map.delete(&1, :type)),
           tags: state.disc
         }}
    end
  end

  defp line("FILE " <> rest, state) do
    state = close(state)
    %{state | files: state.files ++ [unquote_name(rest)]}
  end

  defp line("TRACK " <> rest, state) do
    state = close(state)
    [number, type] = String.split(rest, ~r/\s+/, parts: 2)

    %{
      state
      | current: %{
          number: String.to_integer(number),
          type: String.upcase(type),
          title: nil,
          performer: nil,
          start: nil
        }
    }
  end

  defp line("INDEX 01 " <> time, %{current: current} = state) when current != nil,
    do: %{state | current: %{current | start: frames(time) * @frame}}

  defp line("TITLE " <> value, %{current: nil} = state),
    do: put_in(state.disc[:title], unquote_name(value))

  defp line("TITLE " <> value, state),
    do: %{state | current: %{state.current | title: unquote_name(value)}}

  defp line("PERFORMER " <> value, %{current: nil} = state),
    do: put_in(state.disc[:performer], unquote_name(value))

  defp line("PERFORMER " <> value, state),
    do: %{state | current: %{state.current | performer: unquote_name(value)}}

  defp line("REM DATE " <> value, %{current: nil} = state),
    do: put_in(state.disc[:date], unquote_name(value))

  defp line("REM GENRE " <> value, %{current: nil} = state),
    do: put_in(state.disc[:genre], unquote_name(value))

  defp line(_other, state), do: state

  defp close(%{current: nil} = state), do: state

  defp close(%{current: track} = state),
    do: %{state | tracks: [track | state.tracks], current: nil}

  # "FILE \"x.flac\" WAVE" and "\"Name\"" and bare words.
  defp unquote_name(value) do
    case Regex.run(~r/^"(.*)"/, value) do
      [_, inner] -> inner
      _ -> value |> String.split(~r/\s+/, parts: 2) |> hd()
    end
  end

  defp frames(time) do
    [minutes, seconds, frames] = time |> String.split(":") |> Enum.map(&String.to_integer/1)
    (minutes * 60 + seconds) * 75 + frames
  end

  @doc """
  Where each track starts and ends in an image of `total` samples:
  `{:ok, [%{number, title, performer, start, finish, samples}]}` (`finish`
  is exclusive), or `{:error, why}` for a cue sheet that doesn't fit.
  """
  def plan(%{tracks: [first | _] = tracks}, total) when is_integer(total) do
    starts = Enum.map(tracks, & &1.start)

    cond do
      first.start != 0 ->
        {:error, "there's audio before track 1 (a hidden track), which Cantella can't split yet"}

      starts != Enum.sort(Enum.uniq(starts)) ->
        {:error, "its cue sheet's tracks aren't in order"}

      List.last(starts) >= total ->
        {:error, "its cue sheet has a track starting past the end of the audio"}

      true ->
        finishes = tl(starts) ++ [total]

        {:ok,
         for {track, finish} <- Enum.zip(tracks, finishes) do
           Map.merge(track, %{finish: finish, samples: finish - track.start})
         end}
    end
  end

  @doc """
  Splits `image` into FLAC files in `dir`, one per planned track, named
  `NN - Title.flac` with tags from the cue (`tags` as `parse_cue/1` gives,
  merged under each track's own). Returns `{:ok, [%{number, path,
  samples}]}`. Nothing outside `dir` is touched, and an existing file is
  never overwritten.
  """
  def split(image, plan, dir, tags \\ %{}) do
    with :ok <- cd_audio(image),
         files = for(track <- plan, do: {track, Path.join(dir, file_name(track))}),
         :ok <- none_exist(files),
         :ok <- File.mkdir_p(dir),
         :ok <- run_ffmpeg(image, files, tags, length(plan)),
         {:ok, done} <- confirm(files) do
      {:ok, done}
    end
  end

  defp cd_audio(image) do
    case FFprobe.probe(image) do
      {:ok, %{sample_rate: 44_100, channels: 2, bit_depth: depth}} when depth in [16, nil] ->
        :ok

      {:ok, _} ->
        {:error, "it isn't CD audio (16-bit, 44.1 kHz stereo)"}

      {:error, _} ->
        {:error, "its audio couldn't be read"}
    end
  end

  defp none_exist(files) do
    case Enum.find(files, fn {_track, path} -> File.exists?(path) end) do
      nil -> :ok
      {_track, path} -> {:error, "#{Path.basename(path)} already exists, so nothing was split"}
    end
  end

  @doc false
  def file_name(%{number: number, title: title}) do
    clean =
      (title || "Track #{number}") |> String.replace(~r/[\/\\:*?"<>|]+/, "_") |> String.trim()

    "#{String.pad_leading(to_string(number), 2, "0")} - #{clean}.flac"
  end

  # One pass over the image: every track is cut from the same decode, at
  # exact samples.
  defp run_ffmpeg(image, files, tags, count) do
    split_outputs = Enum.map_join(1..count, "", &"[s#{&1}]")

    cuts =
      for {{track, _path}, n} <- Enum.with_index(files, 1) do
        "[s#{n}]atrim=start_sample=#{track.start}:end_sample=#{track.finish},asetpts=N/SR/TB[o#{n}]"
      end

    graph = "[0:a:0]asplit=#{count}#{split_outputs};" <> Enum.join(cuts, ";")

    outputs =
      for {{track, path}, n} <- Enum.with_index(files, 1) do
        ["-map", "[o#{n}]", "-c:a", "flac", "-bitexact"] ++ metadata(track, tags, count) ++ [path]
      end

    args =
      ~w(-nostdin -v error -i) ++ [image] ++ ["-filter_complex", graph] ++ Enum.concat(outputs)

    case System.cmd(ffmpeg(), args, stderr_to_stdout: true) do
      {_out, 0} ->
        :ok

      {out, _} ->
        Enum.each(files, fn {_track, path} -> File.rm(path) end)
        {:error, "ffmpeg couldn't split it: #{String.slice(String.trim(out), 0, 300)}"}
    end
  end

  defp metadata(track, tags, count) do
    pairs = [
      title: track.title,
      artist: track.performer || tags[:performer],
      album_artist: tags[:performer],
      album: tags[:title],
      date: tags[:date],
      genre: tags[:genre],
      track: "#{track.number}/#{count}"
    ]

    for {key, value} <- pairs, value not in [nil, ""], reduce: [] do
      acc -> acc ++ ["-metadata", "#{key}=#{value}"]
    end
  end

  # Every file must be exactly as long as planned, or none is kept.
  defp confirm(files) do
    wrong =
      Enum.find(files, fn {track, path} -> FFprobe.samples(path) != track.samples end)

    case wrong do
      nil ->
        {:ok,
         for(
           {track, path} <- files,
           do: %{number: track.number, path: path, samples: track.samples}
         )}

      {track, _} ->
        Enum.each(files, fn {_track, path} -> File.rm(path) end)
        {:error, "track #{track.number} didn't come out the length the cue sheet gives"}
    end
  end

  @doc """
  The checksums of each split track, as a ripper would give them for the
  disc: `{:ok, [%{number, "crc", "ar_v1", "ar_v2", "ctdb", ...}]}` (the
  keys `Checksums.finish/1` gives). `total` is the whole image's samples.
  """
  def checksums(tracks, plan, total) do
    last = length(plan)

    results =
      for %{number: number, path: path, samples: samples} <- tracks do
        state = Checksums.new(samples, number == 1, number == last, total)

        case Verifier.decode(path, state, &Checksums.update/2) do
          {:ok, state} -> {:ok, Map.put(Checksums.finish(state), "number", number)}
          {:error, _} = error -> error
        end
      end

    case Enum.find(results, &match?({:error, _}, &1)) do
      nil -> {:ok, Enum.map(results, &elem(&1, 1))}
      {:error, why} -> {:error, why}
    end
  end

  defp ffmpeg do
    path = Conversion.ffmpeg_path()
    System.find_executable(path) || path
  end
end
