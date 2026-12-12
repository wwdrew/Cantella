defmodule Cantella.RipLogs.Verifier do
  @moduledoc """
  Checks a Release's files against the rip logs placed on them (#22,
  slice 2). Each file is decoded once, with the configured ffmpeg, and
  its CRC32 and AccurateRip checksums compared with what each log gave
  for it; matching any log is enough. The audio is compared, never the
  tags, so a file retagged or recompressed since still matches.

  A whole-disc rip split into a file per track has only the disc's
  checksum: those files are decoded joined, in order, and each matches
  when the whole does.

  A file is checked again only when its audio or what its logs say
  changes, unless an Editor asks.
  """

  import Ecto.Query

  alias Cantella.{Conversion, Repo}
  alias Cantella.Library.AudioFile
  alias Cantella.Media.FFprobe
  alias Cantella.RipLogs.{Checksums, Log, Verification}

  # What's computed; results from before a change are computed again.
  # 2: CTDB's track CRC.
  @version 2

  @doc "Checks the files of a Release that are due, or all of them with `force: true`."
  def verify_release(release_id, opts \\ []) do
    logs =
      Repo.all(from l in Log, where: l.release_id == ^release_id and not is_nil(l.disc_number))

    targets = targets(logs)

    seen =
      Map.new(
        Repo.all(from v in Verification, where: v.release_id == ^release_id),
        &{&1.audio_file_id, &1}
      )

    # Files no log describes any more.
    gone = Map.keys(seen) -- Map.keys(targets)
    Repo.delete_all(from v in Verification, where: v.audio_file_id in ^gone)

    files =
      Repo.all(from f in AudioFile, where: f.id in ^Map.keys(targets), preload: :storage_root)

    due =
      for file <- files,
          entries = targets[file.id],
          opts[:force] || due?(seen[file.id], file, entries),
          into: %{},
          do: {file.id, entries}

    joined = joined(logs, files, due)

    for file <- files, entries = targets[file.id] do
      if Map.has_key?(due, file.id),
        do: file |> verify(entries, joined) |> save(file, release_id),
        else: relink(seen[file.id], entries)
    end

    :ok
  end

  # Logs are stored afresh each time they're read, so a result still
  # current is pointed at the same logs' new rows.
  defp relink(%Verification{} = seen, entries) do
    ids = Map.new(entries, &{{&1.log.path, &1.log.session}, &1.log.id})

    comparisons =
      Enum.map(seen.comparisons, &Map.put(&1, "log_id", ids[{&1["path"], &1["session"]}]))

    seen
    |> Ecto.Changeset.change(
      comparisons: comparisons,
      rip_log_id: judged_by(seen.verdict, comparisons)
    )
    |> Repo.update!()
  end

  # The log a verdict rests on: the one matched, or the first compared.
  defp judged_by(:matches, comparisons),
    do: Enum.find_value(comparisons, &(&1["matches"] && &1["log_id"]))

  defp judged_by(:mismatch, comparisons),
    do: Enum.find_value(comparisons, &(&1["expected"] != %{} && &1["log_id"]))

  defp judged_by(_verdict, _comparisons), do: nil

  # Each file a log describes, with what each log says of it.
  defp targets(logs) do
    tracks =
      for log <- logs, track <- log.tracks, id <- track["audio_file_ids"] || [] do
        {id, %{log: log, kind: :track, entry: track}}
      end

    images =
      for log <- logs, log.image, id <- log.image["audio_file_ids"] || [] do
        {id, %{log: log, kind: :image, entry: log.image}}
      end

    Enum.group_by(tracks ++ images, &elem(&1, 0), &elem(&1, 1))
  end

  # Each split whole-disc rip with a file due, its files decoded joined.
  defp joined(logs, files, due) do
    by_id = Map.new(files, &{&1.id, &1})

    for log <- logs,
        ids = split(log),
        Enum.any?(ids, &Map.has_key?(due, &1)),
        into: %{} do
      parts = Enum.map(ids, &by_id[&1])
      {log.id, if(Enum.all?(parts), do: compute_joined(parts), else: {:error, :missing})}
    end
  end

  defp split(%Log{image: %{"audio_file_ids" => [_, _ | _] = ids}}), do: ids
  defp split(_log), do: nil

  defp compute_joined(files) do
    paths = Enum.map(files, &Path.join(&1.storage_root.path, &1.relative_path))
    lengths = Enum.map(paths, &FFprobe.samples/1)

    with :ok <- Enum.find(Enum.map(files, &cd_audio/1), :ok, &(&1 != :ok)),
         true <-
           Enum.all?(lengths, &is_integer/1) || {:error, "Its exact length couldn't be read"},
         total = Enum.sum(lengths),
         {:ok, state} <-
           Enum.reduce_while(paths, {:ok, Checksums.new(total, false, false)}, fn path,
                                                                                  {:ok, st} ->
             case decode(path, st) do
               {:ok, st} -> {:cont, {:ok, st}}
               error -> {:halt, error}
             end
           end) do
      computed = Checksums.finish(state)

      if computed["samples"] == total,
        do: {:ok, computed},
        else: {:error, "It couldn't be decoded whole"}
    end
  end

  defp due?(nil, _file, _entries), do: true

  defp due?(%Verification{} = seen, file, entries),
    do:
      seen.audio_hash != file.audio_hash or seen.computed["expected"] != expected_key(entries) or
        seen.computed["version"] != @version

  defp expected_key(entries) do
    entries
    |> Enum.map(&{&1.log.path, &1.log.session, expected(&1)})
    |> Enum.sort()
    |> :erlang.term_to_binary()
    |> then(&Base.encode16(:crypto.hash(:sha256, &1)))
  end

  # The checksums a log gives for a file, as comparable here.
  defp expected(%{log: log, kind: :track, entry: track}) do
    %{
      "crc" => if(log.crc_counts_silence, do: track["copy_crc"]),
      "ar_v1" => track["ar_v1"],
      "ar_v2" => track["ar_v2"]
    }
    |> Map.reject(fn {_, v} -> is_nil(v) end)
  end

  defp expected(%{log: log, kind: :image, entry: image}) do
    if log.crc_counts_silence && image["copy_crc"], do: %{"crc" => image["copy_crc"]}, else: %{}
  end

  @doc false
  def verify(%AudioFile{} = file, entries, joined \\ %{}) do
    key = expected_key(entries)

    with :ok <- cd_audio(file),
         {:ok, computed} <- compute(file, entries) do
      comparisons =
        for entry <- entries do
          # A split disc's files are compared joined; when they couldn't
          # be, the disc's checksum says nothing of this one.
          {wanted, against} =
            case entry do
              %{kind: :image, log: %{id: id}} when is_map_key(joined, id) ->
                case joined[id] do
                  {:ok, whole} -> {expected(entry), whole}
                  _ -> {%{}, %{}}
                end

              _ ->
                {expected(entry), computed}
            end

          now = Map.take(against, Map.keys(wanted))

          %{
            "log_id" => entry.log.id,
            "path" => entry.log.path,
            "session" => entry.log.session,
            "expected" => wanted,
            "matches" => wanted != %{} and wanted == now
          }
        end

      compared = Enum.filter(comparisons, &(&1["expected"] != %{}))

      {verdict, reason} =
        cond do
          Enum.any?(compared, & &1["matches"]) -> {:matches, nil}
          compared != [] -> {:mismatch, nil}
          true -> {:unverifiable, "Its log gives no checksums for it"}
        end

      %{
        verdict: verdict,
        rip_log_id: judged_by(verdict, comparisons),
        reason: reason,
        computed: Map.merge(computed, %{"expected" => key, "version" => @version}),
        comparisons: comparisons
      }
    else
      {:error, reason} ->
        %{
          verdict: :unverifiable,
          rip_log_id: nil,
          reason: reason,
          computed: %{"expected" => key, "version" => @version},
          comparisons: []
        }
    end
  end

  defp cd_audio(%AudioFile{sample_rate: 44_100, channels: 2, bit_depth: depth})
       when depth in [16, nil],
       do: :ok

  defp cd_audio(_file), do: {:error, "It isn't CD audio (16-bit, 44.1 kHz stereo)"}

  # Decoded once: a track's place on its disc decides which samples
  # AccurateRip leaves out.
  defp compute(file, entries) do
    path = Path.join(file.storage_root.path, file.relative_path)

    {first, last, disc} =
      case Enum.find(entries, &(&1.kind == :track)) do
        %{log: log, entry: %{"position" => position}} when is_integer(position) ->
          {position == 1, position == log.audio_tracks, disc_samples(log)}

        _ ->
          {false, false, nil}
      end

    with samples when is_integer(samples) <-
           FFprobe.samples(path) || {:error, "Its exact length couldn't be read"},
         {:ok, state} <- decode(path, Checksums.new(samples, first, last, disc)) do
      computed = Checksums.finish(state)

      if computed["samples"] == samples,
        do: {:ok, computed},
        else: {:error, "It couldn't be decoded whole"}
    end
  end

  # The disc's audio, from its first audio track to the end of its last.
  defp disc_samples(%Log{toc: [first | _] = toc, audio_tracks: count}) do
    last = Enum.at(toc, (count || length(toc)) - 1)
    (last["end"] + 1 - first["start"]) * 588
  end

  defp disc_samples(_log), do: nil

  defp decode(path, state), do: decode(path, state, &Checksums.update/2)

  @doc "Decodes a file to 16-bit PCM with the configured ffmpeg, feeding it to `update`."
  def decode(path, state, update) do
    args =
      ~w(-nostdin -v error -protocol_whitelist file,pipe -i) ++
        [path] ++ ~w(-map 0:a:0 -c:a pcm_s16le -f s16le -)

    port =
      Port.open({:spawn_executable, ffmpeg()}, [:binary, :exit_status, args: args])

    receive_pcm(port, state, update)
  end

  defp receive_pcm(port, state, update) do
    receive do
      {^port, {:data, bytes}} -> receive_pcm(port, update.(state, bytes), update)
      {^port, {:exit_status, 0}} -> {:ok, state}
      {^port, {:exit_status, _}} -> {:error, "It couldn't be decoded"}
    after
      60_000 ->
        Port.close(port)
        {:error, "Decoding it stopped answering"}
    end
  end

  defp ffmpeg do
    path = Conversion.ffmpeg_path()
    System.find_executable(path) || path
  end

  defp save(result, file, release_id) do
    now = DateTime.utc_now(:second)

    Repo.insert_all(
      Verification,
      [
        Map.merge(result, %{
          audio_file_id: file.id,
          release_id: release_id,
          audio_hash: file.audio_hash,
          checked_at: now,
          inserted_at: now,
          updated_at: now
        })
      ],
      on_conflict: {:replace_all_except, [:audio_file_id, :inserted_at]},
      conflict_target: :audio_file_id
    )
  end
end
