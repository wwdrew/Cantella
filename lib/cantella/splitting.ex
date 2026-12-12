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

  alias Cantella.{Authorization, Conversion, Repo}
  alias Cantella.Accounts.Scope
  alias Cantella.Catalogue.Release
  alias Cantella.Library.RecycleBin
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
      ~w(-nostdin -v error -protocol_whitelist file,pipe -i) ++
        [image] ++ ["-filter_complex", graph] ++ Enum.concat(outputs)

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

  ## A Release that's one disc in one file

  @doc """
  Whether a Release is a disc ripped as one FLAC with a cue sheet beside
  it that splits it into two or more tracks: `{:ok, %{file, path, cue_path,
  cue}}`; `{:error, why}` when its cue sheet is there but can't be read
  as one Cantella splits; or `:none`. Cheap: it reads the folder and the
  cue sheet, not the audio.
  """
  def for_release(%Release{} = release) do
    files =
      for track <- release.tracks,
          file <- track.audio_files,
          is_nil(file.recycled_at) and is_nil(file.missing_since),
          do: file

    with [%{format: :flac} = file] <- files,
         file = Repo.preload(file, :storage_root),
         path = Path.join(file.storage_root.path, file.relative_path),
         {:ok, cue_path, cue} <- cue_for(path) do
      {:ok, %{file: file, path: path, cue_path: cue_path, cue: cue}}
    else
      {:error, why} -> {:error, why}
      _ -> :none
    end
  end

  @doc """
  The cue sheet beside an audio file that names it, or the only one there,
  with two or more tracks: `{:ok, cue_path, cue}`. `{:error, why}` when the
  cue sheet for it can't be read as one (it names several files, say), and
  `:none` when there isn't one.
  """
  def cue_for(image) do
    dir = Path.dirname(image)
    name = image |> Path.basename() |> String.downcase()

    read =
      with {:ok, names} <- File.ls(dir) do
        for entry <- Enum.sort(names),
            String.downcase(Path.extname(entry)) == ".cue",
            {:ok, text} <- [read_text(Path.join(dir, entry))],
            do: {Path.join(dir, entry), text, parse_cue(text)}
      else
        _ -> []
      end

    cues =
      for {path, _text, {:ok, cue}} <- read, length(cue.tracks) >= 2, do: {path, cue}

    named =
      Enum.find(cues, fn {_path, cue} -> String.downcase(Path.basename(cue.file)) == name end)

    case named || (match?([_], cues) && hd(cues)) do
      {path, cue} -> {:ok, path, cue}
      _ -> refused(read, name)
    end
  end

  # A cue sheet that couldn't be read as one, when it's the only one there
  # or it names the file.
  defp refused(read, name) do
    failed = for {_path, text, {:error, why}} <- read, do: {text, why}

    mentions =
      Enum.filter(failed, fn {text, _} -> String.contains?(String.downcase(text), name) end)

    case {mentions, read} do
      {[{_, why} | _], _} -> {:error, why}
      {[], [{_path, _text, {:error, why}}]} -> {:error, why}
      _ -> :none
    end
  end

  # Cue sheets are UTF-8 or, from older rippers, Latin-1.
  defp read_text(path) do
    with {:ok, %File.Stat{size: size}} when size < 1_000_000 <- File.stat(path),
         {:ok, bytes} <- File.read(path) do
      if String.valid?(bytes),
        do: {:ok, bytes},
        else: {:ok, :unicode.characters_to_binary(bytes, :latin1)}
    else
      _ -> :error
    end
  end

  @doc """
  What splitting would do, read from the audio: `{:ok, %{plan, total, dir,
  tags, bin?}}` or `{:error, why}`. Nothing is written.
  """
  def preview(%{file: file, path: path, cue: cue}) do
    with total when is_integer(total) <-
           FFprobe.samples(path) || {:error, "its length couldn't be read"},
         :ok <- cd_audio(path),
         {:ok, plan} <- plan(cue, total) do
      {:ok,
       %{
         plan: plan,
         total: total,
         dir: Path.dirname(path),
         image: file.relative_path,
         tags: cue.tags,
         bin?: RecycleBin.path() != nil
       }}
    end
  end

  @doc """
  Queues splitting a Release's disc image, as an Editor approved: its
  tracks are written beside it, proved to join back into exactly the
  image, and only then is the image moved to the Recycle Bin (which must
  be set). Returns `:ok`, or `{:error, why}`.
  """
  def start(%Scope{} = scope, %Release{} = release) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         {:ok, found} <- detected(release),
         {:ok, _preview} <- preview(found),
         {:bin, bin} when is_binary(bin) <- {:bin, RecycleBin.path()} do
      case Oban.insert(
             Cantella.Splitting.Worker.new(
               %{release_id: release.id, user_id: scope.user.id},
               meta: %{label: "Splitting #{release.title} into tracks"}
             )
           ) do
        {:ok, _job} -> :ok
        {:error, _} -> {:error, "It couldn't be queued."}
      end
    else
      {:bin, nil} ->
        {:error, "Set a Recycle Bin in Settings → Storage Roots first: the image goes there."}

      {:error, _} = error ->
        error

      other ->
        other
    end
  end

  defp detected(release) do
    case for_release(release) do
      {:ok, found} -> {:ok, found}
      {:error, why} -> {:error, "Cantella can't split it: #{why}."}
      :none -> {:error, "It isn't a disc in one file with a cue sheet any more."}
    end
  end

  @doc false
  # The job: split, prove, then move the image away and scan.
  def perform(%Scope{} = scope, %Release{} = release) do
    with {:ok, found} <- detected(release),
         {:ok, preview} <- preview(found),
         :ok <- split_and_prove(found, preview),
         {:ok, _batch} <-
           RecycleBin.recycle(scope, [found.file],
             title: "#{release.title} (disc image, split)",
             release_id: release.id
           ) do
      Cantella.Library.queue_scan(found.file.storage_root)
      {:ok, length(preview.plan)}
    else
      {:error, why} when is_binary(why) -> {:error, why}
      other -> other
    end
  end

  # The tracks are made in a hidden folder, which Scans skip, and come out
  # only once proved. A split cut short (a restart, a full disk) leaves no
  # half-written tracks in the album, and can simply be run again.
  defp split_and_prove(found, preview) do
    staging = Path.join(preview.dir, ".cantella-split")
    finals = Enum.map(preview.plan, &Path.join(preview.dir, file_name(&1)))
    File.rm_rf(staging)

    try do
      with :ok <- none_exist(Enum.map(finals, &{nil, &1})),
           {:ok, tracks} <- split(found.path, preview.plan, staging, found.cue.tags),
           :ok <- prove(found.path, tracks) do
        move_out(tracks, preview.dir)
      end
    after
      File.rm_rf(staging)
    end
  end

  # A hard link fails when the name is taken, so nothing is overwritten.
  # Disks without hard links get a rename, after looking.
  defp move_out(tracks, dir) do
    Enum.reduce_while(tracks, [], fn track, moved ->
      to = Path.join(dir, Path.basename(track.path))

      case place(track.path, to) do
        :ok ->
          {:cont, [to | moved]}

        {:error, reason} ->
          Enum.each(moved, &File.rm/1)

          {:halt,
           {:error,
            "#{Path.basename(to)} couldn't be put in place (#{reason}), so nothing was split"}}
      end
    end)
    |> case do
      {:error, _} = error -> error
      _moved -> :ok
    end
  end

  defp place(from, to) do
    case :file.make_link(from, to) do
      :ok ->
        :ok

      {:error, :eexist} ->
        {:error, :eexist}

      {:error, _} ->
        if File.exists?(to), do: {:error, :eexist}, else: File.rename(from, to)
    end
  end

  @doc """
  Proves the tracks are the image: their audio, joined in order, hashes
  the same as the image's. Removes them and says why if not, or if it
  can't be checked.
  """
  def prove(image, tracks) do
    result =
      with {:ok, whole} <- hash(image),
           {:ok, joined} <- hash_all(Enum.map(tracks, & &1.path)) do
        if whole == joined,
          do: :ok,
          else:
            {:error, "the tracks didn't join back into exactly the image, so they were removed"}
      end

    if result != :ok, do: Enum.each(tracks, &File.rm(&1.path))
    result
  end

  defp hash(path), do: hash_all([path])

  defp hash_all(paths) do
    update = fn state, bytes -> :crypto.hash_update(state, bytes) end

    Enum.reduce_while(paths, {:ok, :crypto.hash_init(:sha256)}, fn path, {:ok, state} ->
      case Verifier.decode(path, state, update) do
        {:ok, state} -> {:cont, {:ok, state}}
        {:error, why} -> {:halt, {:error, why}}
      end
    end)
    |> case do
      {:ok, state} -> :crypto.hash_final(state)
      error -> error
    end
    |> then(fn
      {:error, _} = error -> error
      digest -> {:ok, digest}
    end)
  end
end
