defmodule Cantella.Conversion.Planner do
  @moduledoc """
  What converting a Release into a Storage Root would do (#37): each
  Audio File's Copy, named by the root's Naming Pattern, and whether it's
  converted, copied as it is, or skipped and why.

  A lossless original is converted, unless it's already in the format at
  or under its quality. A lossy one is copied as it is: converting it to
  another lossy format would only lose more. Nothing is ever overwritten:
  a name that's taken, by a file on disk, a missing file, or another file
  in the plan, is skipped, and one already holding this original's Copy
  is Already converted.
  """

  import Ecto.Query

  alias Cantella.{Conversion, Library, Naming, Repo}
  alias Cantella.Catalogue.Release
  alias Cantella.Conversion.{CopyFile, Tags}
  alias Cantella.Library.{AudioFile, FileType, StorageRoot}
  alias Cantella.Naming.Pattern
  alias Cantella.Tagging.Profile

  @extensions %{
    "aac" => ".m4a",
    "alac" => ".m4a",
    "opus" => ".opus",
    "mp3" => ".mp3",
    "flac" => ".flac"
  }
  @lossless ["alac", "flac"]

  # Rough kilobits a second each quality makes, for the size estimate.
  @mp3_vbr_kbps [245, 225, 190, 175, 165, 130, 115, 100, 85, 65]
  @fdk_vbr_kbps %{1 => 64, 2 => 80, 3 => 112, 4 => 144, 5 => 224}

  def extension(format), do: Map.fetch!(@extensions, format)
  def lossless_format?(format), do: format in @lossless

  @doc """
  The plan, or why there can't be one. Returns `%{root, format, encoder,
  settings, files: [entry], skipped: [entry], bytes, free, not_carried,
  notices}`, where an entry is `%{file, from, to, action, bytes, reason}`.
  """
  def plan(%Release{} = release, %StorageRoot{} = root, format) do
    with {:ok, ffmpeg} <- ffmpeg(),
         {:ok, nodes} <- Pattern.parse(Naming.pattern_for(root)) do
      settings = Conversion.settings()
      encoder = Conversion.aac_encoder(ffmpeg)
      missing = Conversion.missing_formats(ffmpeg)
      writable = Library.check_storage_root(root).status == :ok
      release = Naming.prepare(release)

      entries =
        for track <- release.tracks, {file, in_root?} <- source(track, root) do
          action = action(file, format, settings)
          ext = if action == :copy, do: Path.extname(file.relative_path), else: extension(format)
          vars = Naming.variables(release, track, file)

          {to, reason} =
            case Naming.path(nodes, vars, ext) do
              {:ok, to} -> {to, nil}
              {:error, message} -> {nil, message}
            end

          entry = %{
            file: file,
            from: file.relative_path,
            to: to,
            action: action,
            bytes: bytes(file, action, format, settings, encoder),
            reason: reason
          }

          if in_root? do
            %{entry | to: nil, bytes: 0, reason: in_root_reason(root)}
          else
            %{entry | reason: entry.reason || reason(entry, root, format, writable, missing)}
          end
        end
        |> clashes()

      {skipped, files} = Enum.split_with(entries, & &1.reason)
      converted = Enum.filter(files, &(&1.action == :convert))

      not_carried =
        converted
        |> Enum.flat_map(
          &Tags.not_carried(&1.file, target_tag_format(format), lossless?(&1.file, format))
        )
        |> Enum.uniq()
        |> Enum.sort()

      {:ok,
       %{
         root: root,
         format: format,
         encoder: if(format == "aac", do: encoder),
         settings: settings,
         files: files,
         skipped: skipped,
         bytes: files |> Enum.map(& &1.bytes) |> Enum.sum(),
         free: free_bytes(root.path),
         not_carried: not_carried,
         notices: notices(files, format)
       }}
    end
  end

  # A Track's original, or, when all its files are in the target root
  # already, its first there: skipped, with why, rather than left out.
  defp source(track, root) do
    case best(track, root) do
      [file] -> [{file, false}]
      [] -> track.audio_files |> Enum.take(1) |> Enum.map(&{&1, true})
    end
  end

  defp in_root_reason(root),
    do: "already in #{root.name}: Copies go in a Storage Root of their own"

  # The Track's best present Audio File outside the target root: the
  # original its Copy is made from. A Track whose files are all missing
  # shows its first, to be skipped as Missing.
  defp best(track, root) do
    candidates = Enum.reject(track.audio_files, &(&1.storage_root_id == root.id))

    case Enum.filter(candidates, &is_nil(&1.missing_since)) do
      [] ->
        Enum.take(candidates, 1)

      present ->
        best = present |> Enum.map(&{FileType.of(&1), &1.bitrate}) |> FileType.sort() |> hd()

        # Among equals, one in a Lossless library (#132), the masters.
        lossless_roots =
          Repo.all(from r in StorageRoot, where: r.holds == "lossless", select: r.id)

        [
          present
          |> Enum.filter(&(FileType.of(&1) == best))
          |> Enum.max_by(&{&1.storage_root_id in lossless_roots, &1.bitrate || 0})
        ]
    end
  end

  defp ffmpeg do
    case Conversion.ffmpeg() do
      {:ok, ffmpeg} -> {:ok, ffmpeg}
      {:error, _} -> {:error, :no_ffmpeg}
    end
  end

  @doc "The tag format a Copy in `format` is written in."
  def target_tag_format(format) when format in ["aac", "alac"], do: "mp4"
  def target_tag_format("opus"), do: "vorbis"
  def target_tag_format("flac"), do: "vorbis"
  def target_tag_format("mp3"), do: "id3"

  @doc "Whether both the original and its Copy in `format` are lossless."
  def lossless?(file, format), do: lossless_source?(file) and format in @lossless

  # Only formats Cantella already converts from; new lossless formats
  # (WAV/AIFF/WV) wait until tag carry-over is supported.
  defp lossless_source?(file),
    do: file.format in [:flac, :m4a] and FileType.lossless?(file.format, file.codec)

  # Lossy originals, and lossless ones already in the format at or under
  # its quality, are copied as they are.
  defp action(file, format, settings) do
    cond do
      not lossless_source?(file) -> :copy
      format == "alac" and file.format == :m4a -> :copy
      format == "flac" and file.format == :flac and not reduces?(file, settings) -> :copy
      true -> :convert
    end
  end

  defp reduces?(file, settings),
    do:
      settings["flac"]["reduce"] and
        ((file.bit_depth || 16) > 16 or (file.sample_rate || 44_100) > 44_100)

  defp reason(entry, root, format, writable, missing) do
    cond do
      entry.file.missing_since ->
        "Missing"

      entry.action == :convert and format in missing ->
        "This ffmpeg can't make #{Conversion.format_name(format)}"

      not writable ->
        "#{root.name} is read-only"

      true ->
        taken(entry, root)
    end
  end

  defp taken(entry, root) do
    cond do
      already_converted?(entry, root) ->
        "Already converted"

      File.exists?(Path.join(root.path, entry.to)) ->
        "Something's already at #{entry.to}"

      Repo.exists?(
        from f in AudioFile, where: f.storage_root_id == ^root.id and f.relative_path == ^entry.to
      ) ->
        "A missing file was last seen at #{entry.to}"

      true ->
        nil
    end
  end

  defp already_converted?(entry, root) do
    File.exists?(Path.join(root.path, entry.to)) and
      Repo.exists?(
        from c in CopyFile,
          where:
            c.original_file_id == ^entry.file.id and c.storage_root_id == ^root.id and
              c.relative_path == ^entry.to and c.status == :done
      )
  end

  defp clashes(entries) do
    counts =
      entries
      |> Enum.reject(& &1.reason)
      |> Enum.frequencies_by(&String.downcase(&1.to))

    Enum.map(entries, fn entry ->
      if is_nil(entry.reason) and counts[String.downcase(entry.to)] > 1,
        do: %{entry | reason: "Another file would also be named #{entry.to}"},
        else: entry
    end)
  end

  defp notices(files, format) do
    copied = Enum.count(files, &(&1.action == :copy and not lossless_source?(&1.file)))

    replaygain =
      Enum.any?(files, fn e ->
        e.action == :convert and not lossless?(e.file, format) and
          Enum.any?(Map.keys(e.file.tags || %{}), &(String.downcase(&1) =~ "replaygain"))
      end)

    Enum.reject(
      [
        if(copied > 0,
          do:
            "#{copied} lossy #{if copied == 1, do: "file is", else: "files are"} copied as they are: converting to another lossy format would only lose more."
        ),
        if(replaygain,
          do:
            if(Cantella.ReplayGain.enabled?(),
              do:
                "ReplayGain isn't carried to a lossy Copy, whose levels differ a little: each Copy's own is measured and written once they're all made.",
              else:
                "ReplayGain isn't carried to a lossy Copy, whose levels differ a little, and measuring is switched off, so the Copies go without."
            )
        )
      ],
      &is_nil/1
    )
  end

  defp bytes(file, :copy, _format, _settings, _encoder), do: file.size || 0

  defp bytes(file, :convert, format, settings, encoder) do
    seconds = (file.duration_ms || 0) / 1000

    case format do
      "alac" ->
        round((file.size || 0) * 1.1)

      "flac" ->
        if reduces?(file, settings) do
          round(
            (file.size || 0) * min(16 / (file.bit_depth || 16), 1) *
              min(44_100 / (file.sample_rate || 44_100), 1)
          )
        else
          file.size || 0
        end

      lossy ->
        round(kbps(lossy, settings, encoder) * 1000 / 8 * seconds)
    end
  end

  defp kbps("aac", settings, "aac_at") do
    s = settings["aac"]["aac_at"]
    if s["mode"] == "tvbr", do: s["tvbr"] * 2, else: s["bitrate"]
  end

  defp kbps("aac", settings, "libfdk_aac") do
    s = settings["aac"]["libfdk_aac"]
    if s["mode"] == "vbr", do: @fdk_vbr_kbps[s["vbr"]], else: s["bitrate"]
  end

  defp kbps("aac", settings, _), do: settings["aac"]["aac"]["bitrate"]
  defp kbps("opus", settings, _), do: settings["opus"]["bitrate"]

  defp kbps("mp3", settings, _) do
    s = settings["mp3"]
    if s["mode"] == "vbr", do: Enum.at(@mp3_vbr_kbps, s["vbr"]), else: s["bitrate"]
  end

  @doc "Free bytes on the disk holding `path`, or nil when it can't be told."
  def free_bytes(path) do
    case System.cmd("df", ["-Pk", path], stderr_to_stdout: true) do
      {out, 0} ->
        with [_header, line | _] <- String.split(out, "\n", trim: true),
             [_fs, _blocks, _used, available | _] <- String.split(line),
             {kb, ""} <- Integer.parse(available) do
          kb * 1024
        else
          _ -> nil
        end

      _ ->
        nil
    end
  rescue
    _ -> nil
  end

  @doc false
  def tag_format_of(file), do: Profile.tag_format(file.format)
end
