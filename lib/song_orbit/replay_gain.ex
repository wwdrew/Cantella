defmodule SongOrbit.ReplayGain do
  @moduledoc """
  ReplayGain 2.0 (#97): each Release's files measured in the background
  with ffmpeg's EBU R128 loudness and true peak, against a −18 LUFS
  reference. A Release's files are measured in sets, one per kind of file
  and Storage Root (its FLACs; its AAC Copies on the phone), and the
  album is the whole set, every disc together (decision 3). Measuring
  only reads files; results are stored, and measured again when a set's
  audio changes. Nothing is written to files here.

  Changes are broadcast on the `"replaygain"` topic.
  """

  import Ecto.Query

  alias SongOrbit.{Authorization, Conversion, Repo, Settings}
  alias SongOrbit.Accounts.Scope
  alias SongOrbit.Catalogue.Track
  alias SongOrbit.Library.AudioFile
  alias SongOrbit.ReplayGain.{Measure, Set, Worker}

  @topic "replaygain"
  @reference -18.0

  def subscribe, do: Phoenix.PubSub.subscribe(SongOrbit.PubSub, @topic)
  def broadcast, do: Phoenix.PubSub.broadcast(SongOrbit.PubSub, @topic, {:replaygain, :changed})

  @doc "The ReplayGain 2.0 reference loudness, in LUFS."
  def reference, do: @reference

  @doc "A loudness's gain to the reference, in dB."
  def gain(lufs) when is_number(lufs), do: @reference - lufs

  ## Settings

  @doc "Whether Releases are measured (they are, unless an Admin switches it off)."
  def enabled?, do: Settings.get("replaygain_enabled", true) != false

  def set_enabled(%Scope{} = scope, on) when is_boolean(on) do
    with :ok <- Authorization.authorize(scope, :manage_settings) do
      Settings.put("replaygain_enabled", on)
      if on, do: queue_sweep()
      :ok
    end
  end

  @doc "How many sets are measured at once."
  def concurrency,
    do: Settings.get("replaygain_concurrency") || max(System.schedulers_online() - 1, 1)

  @doc "Sets how many sets are measured at once (1–32); nil goes back to the default."
  def set_concurrency(%Scope{} = scope, n) do
    with :ok <- Authorization.authorize(scope, :manage_settings) do
      case n do
        nil -> Settings.put("replaygain_concurrency", nil)
        n when is_integer(n) and n in 1..32 -> Settings.put("replaygain_concurrency", n)
        _ -> {:error, :invalid}
      end
      |> case do
        {:error, _} = error ->
          error

        _ ->
          apply_concurrency()
          :ok
      end
    end
  end

  @doc "Scales the measuring queue to `concurrency/0`."
  def apply_concurrency do
    # Queues don't run under Oban's manual testing mode.
    if Oban.config().testing == :disabled,
      do: Oban.scale_queue(queue: :replaygain, limit: concurrency())

    :ok
  end

  ## Queueing

  @doc "At startup: sets how many measurements run at once, and looks for sets to measure."
  def start do
    apply_concurrency()
    if migrated?(), do: queue_sweep()
    :ok
  end

  defp migrated? do
    Ecto.Migrator.migrations(Repo) |> Enum.all?(fn {status, _, _} -> status == :up end)
  end

  def queue_sweep do
    if enabled?(),
      do: Oban.insert(Worker.new(%{"task" => "sweep"}, meta: %{label: "ReplayGain"}))

    :ok
  end

  @doc "Measures a Release's sets soon: those due, or all of them with `force: true`."
  def queue_measure(release_id, opts \\ []) do
    Oban.insert(
      Worker.new(
        %{"task" => "measure", "release_id" => release_id, "force" => opts[:force] == true},
        meta: %{label: "ReplayGain · measuring"}
      )
    )
  end

  @doc false
  def perform(%{"task" => "sweep"}), do: sweep()

  def perform(%{"task" => "measure", "release_id" => id} = args),
    do: measure(id, force: args["force"] == true)

  # Releases with a set never measured, or whose audio changed since.
  defp sweep do
    if enabled?() do
      measured =
        Map.new(Repo.all(Set), &{{&1.release_id, &1.storage_root_id, &1.kind}, &1.audio_key})

      files()
      |> Enum.group_by(& &1.release_id)
      |> Enum.filter(fn {release_id, files} ->
        files
        |> sets()
        |> Enum.any?(fn {{root, kind}, set} ->
          measured[{release_id, root, kind}] != audio_key(set)
        end)
      end)
      |> Enum.each(fn {release_id, _} -> queue_measure(release_id) end)
    end

    :ok
  end

  # Present catalogued files, with their Track's place.
  defp files(release_id \\ nil) do
    query =
      from f in AudioFile,
        join: t in Track,
        on: f.track_id == t.id,
        join: r in assoc(f, :storage_root),
        where: is_nil(f.missing_since) and not is_nil(f.audio_hash),
        order_by: [t.disc_number, t.track_number, f.relative_path],
        select: %{
          id: f.id,
          release_id: t.release_id,
          track_id: t.id,
          storage_root_id: f.storage_root_id,
          kind: fragment("? || coalesce('/' || ?, '')", f.format, f.codec),
          audio_hash: f.audio_hash,
          path: fragment("? || '/' || ?", r.path, f.relative_path)
        }

    query = if release_id, do: where(query, [_f, t], t.release_id == ^release_id), else: query
    Repo.all(query)
  end

  defp sets(files), do: Enum.group_by(files, &{&1.storage_root_id, &1.kind})

  defp audio_key(files) do
    files
    |> Enum.map(&{&1.id, Base.encode16(&1.audio_hash)})
    |> Enum.sort()
    |> :erlang.term_to_binary()
    |> then(&Base.encode16(:crypto.hash(:sha256, &1)))
  end

  ## Measuring

  @doc "Measures one Release's sets now: those due, or all of them with `force: true`."
  def measure(release_id, opts \\ []) do
    files = files(release_id)
    release_tracks = Repo.aggregate(from(t in Track, where: t.release_id == ^release_id), :count)

    seen =
      Map.new(
        Repo.all(from s in Set, where: s.release_id == ^release_id),
        &{{&1.storage_root_id, &1.kind}, &1}
      )

    sets = sets(files)

    # Sets whose files are gone.
    gone = for {key, set} <- seen, not Map.has_key?(sets, key), do: set.id
    Repo.delete_all(from s in Set, where: s.id in ^gone)

    for {{root, kind} = key, set} <- sets,
        opts[:force] || is_nil(seen[key]) || seen[key].audio_key != audio_key(set) do
      result =
        case Measure.album(ffmpeg(), Enum.map(set, & &1.path)) do
          {:ok, %{tracks: tracks, album: album}} ->
            %{
              files:
                Map.new(Enum.zip(set, tracks), fn {file, t} ->
                  {file.id, %{"lufs" => t.lufs, "peak" => t.peak}}
                end),
              album_lufs: album.lufs,
              album_peak: album.peak,
              error: nil
            }

          {:error, message} ->
            %{files: %{}, album_lufs: nil, album_peak: nil, error: message}
        end

      now = DateTime.utc_now(:second)

      Repo.insert_all(
        Set,
        [
          Map.merge(result, %{
            id: Ecto.UUID.generate(),
            release_id: release_id,
            storage_root_id: root,
            kind: kind,
            audio_key: audio_key(set),
            tracks: set |> Enum.map(& &1.track_id) |> Enum.uniq() |> length(),
            release_tracks: release_tracks,
            measured_at: now,
            inserted_at: now,
            updated_at: now
          })
        ],
        on_conflict: {:replace_all_except, [:id, :inserted_at]},
        conflict_target: [:release_id, :storage_root_id, :kind]
      )
    end

    broadcast()
    :ok
  end

  defp ffmpeg do
    path = Conversion.ffmpeg_path()
    System.find_executable(path) || path
  end

  ## Reading

  @doc "A Release's measured sets, with their Storage Roots."
  def for_release(release_id) do
    Repo.all(
      from s in Set,
        where: s.release_id == ^release_id,
        order_by: [s.storage_root_id, s.kind],
        preload: :storage_root
    )
  end

  @doc "One Audio File's measurement and its set's album values, or nil."
  def for_file(%AudioFile{id: id, track_id: track_id}) when not is_nil(track_id) do
    Repo.one(
      from s in Set,
        join: t in Track,
        on: t.release_id == s.release_id,
        where: t.id == ^track_id and fragment("? \\? ?", s.files, ^id),
        limit: 1
    )
    |> case do
      nil -> nil
      set -> %{set: set, track: set.files[id]}
    end
  end

  def for_file(_file), do: nil

  @doc "How measuring stands: sets measured, failed, and waiting."
  def status do
    %{
      measured: Repo.aggregate(from(s in Set, where: is_nil(s.error)), :count),
      failed: Repo.aggregate(from(s in Set, where: not is_nil(s.error)), :count),
      queued:
        Repo.aggregate(
          from(j in Oban.Job,
            where: j.queue == "replaygain" and j.state in ["available", "scheduled", "executing"]
          ),
          :count
        )
    }
  end
end
