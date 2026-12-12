defmodule Cantella.Integrity do
  @moduledoc """
  Whether files with no rip log to check them are still sound (#210). Rot
  changes neither size nor date, so a scan can't see it.

  Each is read again every `RipLogs.audit_days/0` (the rips' own interval;
  0 never): its audio must still hash as it did when first read, and
  decode all the way through; a FLAC must also match the checksum inside
  it. What fails is flagged. Nothing is ever changed.
  """

  import Ecto.Query

  alias Cantella.{Activity, Authorization, Repo, TagSnapshots}
  alias Cantella.Accounts.Scope
  alias Cantella.Integrity.Worker
  alias Cantella.Library.AudioFile
  alias Cantella.RipLogs.{Settings, Verification}

  # Files checked by one job, so its progress shows and a restart loses little.
  @batch 50

  @doc "Queues every file that's due. Runs daily."
  def sweep do
    case Settings.audit_days() do
      0 -> :ok
      days -> due(DateTime.add(DateTime.utc_now(), -days, :day)) |> queue()
    end
  end

  @doc "\"Check everything now\": queues every file, however lately checked."
  def check_all(%Scope{} = scope) do
    with :ok <- Authorization.authorize(scope, :manage_settings) do
      due(DateTime.add(DateTime.utc_now(), 1, :day)) |> queue()
    end
  end

  # Present, readable files with no rip log result (those have their own
  # check), not looked at since `before`; the longest unchecked first.
  defp due(before) do
    logged =
      from v in Verification,
        where: v.verdict in [:matches, :mismatch],
        select: v.audio_file_id

    Repo.all(
      from f in AudioFile,
        where:
          is_nil(f.missing_since) and is_nil(f.recycled_at) and is_nil(f.inspection_error) and
            f.id not in subquery(logged) and
            (is_nil(f.integrity_checked_at) or f.integrity_checked_at < ^before),
        order_by: [asc_nulls_first: f.integrity_checked_at, asc: f.relative_path],
        select: f.id
    )
  end

  defp queue(ids) do
    for batch <- Enum.chunk_every(ids, @batch) do
      {:ok, _} =
        %{"ids" => batch}
        |> Worker.new(meta: %{label: "Check #{length(batch)} files are intact"})
        |> Oban.insert()
    end

    :ok
  end

  @doc false
  def perform(ids, job) do
    files =
      Repo.all(
        from f in AudioFile,
          where: f.id in ^ids and is_nil(f.missing_since) and is_nil(f.recycled_at),
          preload: :storage_root
      )

    for {file, n} <- Enum.with_index(files, 1) do
      check(file)
      Activity.report_progress(job, n, length(files))
    end

    :ok
  end

  @doc "Checks one file and records the answer."
  def check(%AudioFile{} = file) do
    file = Repo.preload(file, :storage_root)
    path = Path.join(file.storage_root.path, file.relative_path)

    # A file that's changed or gone is the next scan's to read, not rot.
    with {:ok, stat} <- File.stat(path, time: :posix),
         true <- stat.size == file.size and stat.mtime == DateTime.to_unix(file.mtime) do
      problem = same_audio(path, file) || decodes(path, file)

      Repo.update_all(from(f in AudioFile, where: f.id == ^file.id),
        set: [integrity_checked_at: DateTime.utc_now(:second), integrity_problem: problem]
      )

      {:ok, problem}
    else
      _ -> :skipped
    end
  end

  defp same_audio(_path, %{audio_hash: nil}), do: nil

  defp same_audio(path, file) do
    case TagSnapshots.capture(path, file.format) do
      {:ok, %{audio_hash: hash}} when hash == file.audio_hash -> nil
      {:ok, _} -> "Its audio is no longer what it was when Cantella first read it"
      {:error, why} -> "It can't be read any more: #{why}"
    end
  end

  # FLAC carries an MD5 of the audio it was made from.
  defp decodes(path, file) do
    stored = if file.format == :flac, do: flac_md5(path)

    {args, lossless?} =
      case stored do
        {md5, codec} -> {["-c:a", codec, "-f", "md5", "-"], md5}
        nil -> {["-f", "null", "-"], false}
      end

    {out, status} =
      System.cmd(
        ffmpeg(),
        [
          "-v",
          "error",
          "-nostdin",
          "-protocol_whitelist",
          "file,pipe",
          "-i",
          path,
          "-map",
          "0:a:0"
        ] ++ args,
        stderr_to_stdout: true
      )

    errors =
      out |> String.split("\n", trim: true) |> Enum.reject(&String.starts_with?(&1, "MD5="))

    cond do
      status != 0 ->
        "It can't be decoded all the way through"

      # A lossless decoder complains only when something's wrong; lossy
      # ones grumble at harmless oddities.
      file.format == :flac and errors != [] ->
        "It can't be decoded all the way through"

      lossless? && not String.contains?(out, "MD5=" <> lossless?) ->
        "Its audio doesn't match the checksum inside the FLAC"

      true ->
        nil
    end
  end

  # `{md5, pcm codec}` from a FLAC's STREAMINFO, or nil when it has none or
  # its sample size can't be decoded to the same bytes.
  defp flac_md5(path) do
    with {:ok, io} <- File.open(path, [:read, :binary]),
         header = IO.binread(io, 10),
         {:ok, _} <- :file.position(io, id3_length(header)),
         <<"fLaC", _type::8, 34::24, info::binary-34>> <- IO.binread(io, 42),
         :ok <- File.close(io),
         <<_::binary-10, _rate::20, _channels::3, bits::5, _total::36, md5::binary-16>> = info,
         codec when codec != nil <- pcm(bits + 1),
         false <- md5 == <<0::128>> do
      {Base.encode16(md5, case: :lower), codec}
    else
      _ -> nil
    end
  end

  # Some taggers put an ID3v2 tag before the FLAC.
  defp id3_length(<<"ID3", _::16, _flags, a, b, c, d>>),
    do: 10 + a * 2_097_152 + b * 16_384 + c * 128 + d

  defp id3_length(_), do: 0

  defp pcm(8), do: "pcm_s8"
  defp pcm(16), do: "pcm_s16le"
  defp pcm(24), do: "pcm_s24le"
  defp pcm(32), do: "pcm_s32le"
  defp pcm(_), do: nil

  defp ffmpeg, do: System.find_executable("ffmpeg") || "ffmpeg"
end
