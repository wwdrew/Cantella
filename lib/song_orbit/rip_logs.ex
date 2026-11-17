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

  alias SongOrbit.Repo
  alias SongOrbit.Catalogue.Track
  alias SongOrbit.Library.{AudioFile, FileType}
  alias SongOrbit.Media.FFprobe
  alias SongOrbit.RipLogs.{Check, Log, Parser, Placement, Worker}

  @topic "rip_logs"

  def subscribe, do: Phoenix.PubSub.subscribe(SongOrbit.PubSub, @topic)
  def broadcast, do: Phoenix.PubSub.broadcast(SongOrbit.PubSub, @topic, {:rip_logs, :changed})

  ## Queueing

  @doc "At startup: looks for logs never read, or changed since."
  def start do
    if migrated?(), do: queue_sweep()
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

  @doc false
  def perform(%{"task" => "sweep"}), do: sweep()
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

  @doc "For Needs attention: how many Releases' logs show problems, and a few of them."
  def attention do
    rows = with_problems()
    %{count: length(rows), examples: rows |> Enum.take(3) |> Enum.map(&elem(&1, 0))}
  end
end
