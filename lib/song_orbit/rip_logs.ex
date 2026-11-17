defmodule SongOrbit.RipLogs do
  @moduledoc """
  Rip logs (#22): the EAC, XLD and whipper logs in a Release's folders,
  read (`Parser`), and each placed on the disc whose files it describes,
  by its contents (`Placement`), never its name. Several discs can share a
  folder. A Release's logs are read again when they or its lossless files
  change.

  What a log says went wrong (read errors, Test and Copy disagreeing, a
  log edited since) shows in Needs attention. Nothing is written to files.
  Changes are broadcast on the `"rip_logs"` topic.
  """

  import Ecto.Query

  alias SongOrbit.{Authorization, Repo, Settings}
  alias SongOrbit.Accounts.Scope
  alias SongOrbit.Catalogue.Track
  alias SongOrbit.Library.{AudioFile, FileType}
  alias SongOrbit.Media.FFprobe

  alias SongOrbit.RipLogs.{
    Check,
    Log,
    Parser,
    Placement,
    Verification,
    Verifier,
    VerifyWorker,
    Worker
  }

  @topic "rip_logs"

  def subscribe, do: Phoenix.PubSub.subscribe(SongOrbit.PubSub, @topic)
  def broadcast, do: Phoenix.PubSub.broadcast(SongOrbit.PubSub, @topic, {:rip_logs, :changed})

  ## Queueing

  @doc "At startup: sets how many checks run at once, and looks for logs never read, or changed since."
  def start do
    apply_concurrency()
    if migrated?(), do: queue_sweep()
    :ok
  end

  ## Settings (#22, slice 3)

  @default_audit_days 30

  @doc """
  How often every checked file is checked again, in days, so bit rot is
  caught: it doesn't change a file's size or date, so a Scan never sees
  it (ADR-0004). 0 means never.
  """
  def audit_days, do: Settings.get("rip_audit_days", @default_audit_days)

  @doc "Sets how often the audit runs (0–365 days; 0 is never, nil the default)."
  def set_audit_days(%Scope{} = scope, days) do
    with :ok <- Authorization.authorize(scope, :manage_settings) do
      case days do
        nil -> Settings.put("rip_audit_days", nil)
        n when is_integer(n) and n in 0..365 -> Settings.put("rip_audit_days", n)
        _ -> {:error, :invalid}
      end
      |> ok()
    end
  end

  @doc "How many files are decoded and checked at once."
  def concurrency, do: Settings.get("rip_verify_concurrency", 1)

  @doc "Sets how many checks run at once (1–32; nil is the default, 1)."
  def set_concurrency(%Scope{} = scope, n) do
    with :ok <- Authorization.authorize(scope, :manage_settings) do
      case n do
        nil -> Settings.put("rip_verify_concurrency", nil)
        n when is_integer(n) and n in 1..32 -> Settings.put("rip_verify_concurrency", n)
        _ -> {:error, :invalid}
      end
      |> ok()
      |> tap(fn _ -> apply_concurrency() end)
    end
  end

  defp ok({:error, _} = error), do: error
  defp ok(_), do: :ok

  @doc "Scales the checking queue to `concurrency/0`."
  def apply_concurrency do
    # Queues don't run under Oban's manual testing mode.
    if Oban.config().testing == :disabled do
      Oban.scale_queue(queue: :rip_verify, limit: concurrency())
    end

    :ok
  end

  defp migrated? do
    Ecto.Migrator.migrations(Repo) |> Enum.all?(fn {status, _, _} -> status == :up end)
  end

  def queue_sweep, do: Oban.insert(Worker.new(%{"task" => "sweep"}, meta: %{label: "Rip logs"}))

  @doc "Reads one Release's logs again soon."
  def queue_check(release_id) do
    Oban.insert(
      Worker.new(%{"task" => "check", "release_id" => release_id}, meta: %{label: "Rip logs"})
    )
  end

  @doc """
  Checks a Release's files against its logs soon: those due, or all of
  them with `force: true` ("Verify now").
  """
  def queue_verify(release_id, opts \\ []) do
    args = %{"release_id" => release_id, "force" => opts[:force] == true}
    Oban.insert(VerifyWorker.new(args, meta: %{label: "Verifying rips"}))
  end

  @doc "Starts the audit now: every checked file checked again."
  def audit_now(%Scope{} = scope) do
    with :ok <- Authorization.authorize(scope, :manage_settings) do
      Repo.all(
        from v in Verification,
          where: not is_nil(v.release_id),
          distinct: true,
          select: v.release_id
      )
      |> Enum.each(&queue_verify(&1, force: true))
    end
  end

  @doc false
  def verify(release_id, opts) do
    :ok = Verifier.verify_release(release_id, opts)
    broadcast()
    :ok
  end

  @doc false
  def perform(%{"task" => "sweep"}), do: sweep()
  def perform(%{"task" => "audit"}), do: audit()
  def perform(%{"task" => "check", "release_id" => id}), do: check(id)

  # Releases whose logs or lossless files changed since they were read.
  defp sweep do
    seen = Map.new(Repo.all(Check), &{&1.release_id, &1.listing})
    by_release = Enum.group_by(lossless_files(), & &1.release_id)

    changed =
      by_release
      |> Enum.filter(fn {release_id, files} -> listing(files) != seen[release_id] end)
      |> Enum.map(&elem(&1, 0))

    # Releases with no lossless files left have nothing to place logs on.
    gone = Map.keys(seen) -- Map.keys(by_release)

    if gone != [] do
      Repo.delete_all(from l in Log, where: l.release_id in ^gone)
      Repo.delete_all(from c in Check, where: c.release_id in ^gone)
    end

    Enum.each(changed, &check/1)
    if gone != [], do: broadcast()
    :ok
  end

  # Every Release with a file last checked longer ago than the audit's
  # interval is checked again in full.
  defp audit do
    case audit_days() do
      0 ->
        :ok

      days ->
        due = DateTime.add(DateTime.utc_now(), -days, :day)

        Repo.all(
          from v in Verification,
            where: v.checked_at < ^due and not is_nil(v.release_id),
            distinct: true,
            select: v.release_id
        )
        |> Enum.each(&queue_verify(&1, force: true))
    end
  end

  @doc "How the checks stand: files by verdict, and when the oldest check was."
  def audit_status do
    counts =
      Repo.all(
        from v in Verification, group_by: v.verdict, select: {v.verdict, count(v.audio_file_id)}
      )
      |> Map.new()

    %{
      counts: counts,
      oldest: Repo.one(from v in Verification, select: min(v.checked_at)),
      queued:
        Repo.aggregate(
          from(j in Oban.Job,
            where: j.queue == "rip_verify" and j.state in ["available", "scheduled", "executing"]
          ),
          :count
        )
    }
  end

  # Present lossless files with their Track's place, by Release.
  defp lossless_files(release_id \\ nil) do
    query =
      from f in AudioFile,
        join: t in Track,
        on: f.track_id == t.id,
        join: r in assoc(f, :storage_root),
        where: is_nil(f.missing_since),
        select: %{
          id: f.id,
          release_id: t.release_id,
          format: f.format,
          codec: f.codec,
          audio_hash: f.audio_hash,
          disc_number: t.disc_number,
          track_number: t.track_number,
          path: fragment("? || '/' || ?", r.path, f.relative_path)
        }

    query = if release_id, do: where(query, [_f, t], t.release_id == ^release_id), else: query
    query |> Repo.all() |> Enum.filter(&FileType.lossless?(&1.format, &1.codec))
  end

  # What a Release's logs are read from: the logs beside its lossless
  # files, and those files' audio.
  defp listing(files) do
    logs =
      for dir <- dirs(files), name <- log_names(dir) do
        path = Path.join(dir, name)

        case File.stat(path, time: :posix) do
          {:ok, stat} -> [path, stat.size, stat.mtime]
          _ -> [path]
        end
      end

    audio =
      files |> Enum.map(&[&1.id, &1.audio_hash && Base.encode16(&1.audio_hash)]) |> Enum.sort()

    :crypto.hash(:sha256, :erlang.term_to_binary({logs, audio})) |> Base.encode16()
  end

  defp dirs(files), do: files |> Enum.map(&Path.dirname(&1.path)) |> Enum.uniq() |> Enum.sort()

  defp log_names(dir) do
    case File.ls(dir) do
      {:ok, names} ->
        names |> Enum.filter(&(String.downcase(Path.extname(&1)) == ".log")) |> Enum.sort()

      _ ->
        []
    end
  end

  ## Reading a Release's logs

  @doc "Reads one Release's logs now, placing each on the disc it describes."
  def check(release_id) do
    files = lossless_files(release_id)
    now = DateTime.utc_now(:second)

    logs =
      for dir <- dirs(files),
          here = Enum.filter(files, &(Path.dirname(&1.path) == dir)),
          discs = discs(here),
          name <- log_names(dir),
          path = Path.join(dir, name),
          {:ok, bytes} <- [File.read(path)],
          {:ok, sessions} <- [Parser.parse(bytes)],
          {session, index} <- Enum.with_index(sessions) do
        session
        |> Placement.place(discs)
        |> row(release_id, path, index, now)
      end

    Repo.transaction(fn ->
      Repo.delete_all(from l in Log, where: l.release_id == ^release_id)
      if logs != [], do: Repo.insert_all(Log, logs)

      Repo.insert_all(
        Check,
        [
          %{
            release_id: release_id,
            listing: listing(files),
            stale: false,
            checked_at: now,
            inserted_at: now,
            updated_at: now
          }
        ],
        on_conflict: {:replace, [:listing, :stale, :checked_at, :updated_at]},
        conflict_target: :release_id
      )
    end)

    if Enum.any?(logs, & &1.disc_number), do: queue_verify(release_id)
    broadcast()
    :ok
  end

  # The files beside a log, by disc then track, with their exact length
  # in samples. A track's number 0 is a hidden track before track 1,
  # which no log's track list includes.
  defp discs(files) do
    files
    |> Enum.reject(&(&1.track_number == 0))
    |> Enum.group_by(&(&1.disc_number || 1))
    |> Enum.sort()
    |> Enum.map(fn {disc, files} ->
      tracks =
        files
        |> Enum.group_by(& &1.track_number)
        |> Enum.sort()
        |> Enum.map(fn {number, files} ->
          %{
            number: number,
            files:
              for f <- files do
                %{id: f.id, name: Path.basename(f.path), samples: FFprobe.samples(f.path)}
              end
          }
        end)

      %{disc: disc, tracks: tracks}
    end)
  end

  defp row(placed, release_id, path, index, now) do
    session = placed.session

    %{
      id: Ecto.UUID.generate(),
      release_id: release_id,
      path: path,
      session: index,
      ripper: session["ripper"],
      version: session["version"],
      language: session["language"],
      signature: String.to_existing_atom(session["signature"]),
      ripped_at: session["ripped_at"],
      drive: session["drive"],
      read_offset: session["read_offset"],
      secure: session["secure"],
      gap_handling: session["gap_handling"],
      range: session["range"] || false,
      toc: session["toc"],
      tracks: session["tracks"],
      image: session["image"],
      disc_number: placed.disc,
      audio_tracks: placed.session["audio_tracks"],
      crc_counts_silence: session["crc_counts_silence"] != false,
      unplaced: placed.unplaced,
      problems: problems(session),
      inserted_at: now,
      updated_at: now
    }
  end

  @doc "What a log session says went wrong, as sentences."
  def problems(session) do
    edited =
      if session["signature"] == "edited",
        do: ["The log was edited after ripping: its signature doesn't match"],
        else: []

    tracks =
      for track <- session["tracks"] || [], problem <- track["problems"] || [] do
        "Track #{track["number"]}: #{problem}"
      end

    image =
      for problem <- (session["image"] || %{})["problems"] || [], do: "Whole disc: #{problem}"

    edited ++ tracks ++ image
  end

  ## Reading results

  @doc "A Release's logs, placed ones by disc first."
  def for_release(release_id) do
    Repo.all(
      from l in Log,
        where: l.release_id == ^release_id,
        order_by: [asc_nulls_last: l.disc_number, asc: l.path, asc: l.session]
    )
  end

  @doc "A Release's files' verdicts, by Audio File ID."
  def verifications(release_id) do
    Repo.all(from v in Verification, where: v.release_id == ^release_id)
    |> Map.new(&{&1.audio_file_id, &1})
  end

  @doc "One Audio File's verdict, with the log it rests on, or nil."
  def verification(audio_file_id) do
    Repo.one(from v in Verification, where: v.audio_file_id == ^audio_file_id, preload: :rip_log)
  end

  @doc "Files whose audio differs from their rip log, with their Release, by Release."
  def mismatches do
    Repo.all(
      from v in Verification,
        join: f in assoc(v, :audio_file),
        where: v.verdict == :mismatch and is_nil(f.missing_since),
        preload: [:rip_log, audio_file: :storage_root, release: :artist]
    )
    |> Enum.group_by(& &1.release)
    |> Enum.sort_by(fn {release, _} -> {release.artist && release.artist.name, release.title} end)
  end

  @doc "Releases whose logs say something went wrong, with those logs."
  def with_problems do
    Repo.all(
      from l in Log,
        where: fragment("cardinality(?) > 0", l.problems),
        order_by: [l.release_id, l.disc_number, l.path, l.session],
        preload: [release: :artist]
    )
    |> Enum.group_by(& &1.release)
    |> Enum.sort_by(fn {release, _} -> {release.artist && release.artist.name, release.title} end)
  end

  @doc """
  For Needs attention: Releases whose logs show problems, and files whose
  audio differs from their log, with a few Releases of each.
  """
  def attention do
    rows = with_problems()
    mismatches = mismatches()

    %{
      count: length(rows),
      examples: rows |> Enum.take(3) |> Enum.map(&elem(&1, 0)),
      mismatches: mismatches |> Enum.map(&length(elem(&1, 1))) |> Enum.sum(),
      mismatch_examples: mismatches |> Enum.take(3) |> Enum.map(&elem(&1, 0))
    }
  end
end
