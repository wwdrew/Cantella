defmodule Cantella.RipLogs.Checking do
  @moduledoc false
  # Read and place a Release's rip logs.

  import Ecto.Query

  alias Cantella.Repo
  alias Cantella.Catalogue.Track
  alias Cantella.Library.{AudioFile, FileType}
  alias Cantella.Media.FFprobe
  alias Cantella.RipLogs.{Check, Log, Parser, Placement}

  @doc false
  def lossless_files(release_id \\ nil) do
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

  # Raised when more kinds of log can be read, so every Release's are
  # read again.
  @reads 2

  # What a Release's logs are read from: the logs beside its lossless
  # files, and those files' audio.
  @doc false
  def listing(files) do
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

    :crypto.hash(:sha256, :erlang.term_to_binary({@reads, logs, audio})) |> Base.encode16()
  end

  @doc false
  def dirs(files), do: files |> Enum.map(&Path.dirname(&1.path)) |> Enum.uniq() |> Enum.sort()

  @doc false
  def log_names(dir) do
    case File.ls(dir) do
      {:ok, names} ->
        names |> Enum.filter(&(String.downcase(Path.extname(&1)) == ".log")) |> Enum.sort()

      _ ->
        []
    end
  end

  @doc "Reads one Release's logs now, placing each on the disc it describes."
  def check(release_id) do
    files = lossless_files(release_id)
    now = DateTime.utc_now(:second)

    read =
      for dir <- dirs(files),
          here = Enum.filter(files, &(Path.dirname(&1.path) == dir)),
          discs = discs(here),
          name <- log_names(dir) do
        path = Path.join(dir, name)

        with {:ok, bytes} <- File.read(path),
             {:ok, sessions} <- Parser.parse(bytes) do
          for {session, index} <- Enum.with_index(sessions) do
            session |> Placement.place(discs) |> row(release_id, path, index, now)
          end
        else
          _ -> path
        end
      end

    {unread, read} = Enum.split_with(read, &is_binary/1)
    logs = Enum.concat(read)

    Repo.transaction(fn ->
      Repo.delete_all(from l in Log, where: l.release_id == ^release_id)
      if logs != [], do: Repo.insert_all(Log, logs)

      Repo.insert_all(
        Check,
        [
          %{
            release_id: release_id,
            listing: listing(files),
            unread: unread,
            stale: false,
            checked_at: now,
            inserted_at: now,
            updated_at: now
          }
        ],
        on_conflict: {:replace, [:listing, :unread, :stale, :checked_at, :updated_at]},
        conflict_target: :release_id
      )
    end)

    if Enum.any?(logs, & &1.disc_number), do: Cantella.RipLogs.queue_verify(release_id)
    Cantella.RipLogs.broadcast()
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
end
