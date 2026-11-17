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

  alias SongOrbit.{Authorization, Conversion, Repo, Settings, Tagging}
  alias SongOrbit.Accounts.Scope
  alias SongOrbit.Catalogue.Track
  alias SongOrbit.Library.AudioFile
  alias SongOrbit.ReplayGain.{Measure, Set, Tags, Worker}
  alias SongOrbit.Tagging.Profile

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

  @doc "Whether AAC and ALAC files get Apple's Sound Check beside ReplayGain (#111; on unless switched off)."
  def soundcheck?, do: Settings.get("replaygain_soundcheck", true) != false

  def set_soundcheck(%Scope{} = scope, on) when is_boolean(on) do
    with :ok <- Authorization.authorize(scope, :manage_settings) do
      Settings.put("replaygain_soundcheck", on)
      # Whether AAC and ALAC files are up to date depends on it.
      Oban.insert(Worker.new(%{"task" => "refresh"}, meta: %{label: "ReplayGain"}))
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

  def perform(%{"task" => "refresh"}) do
    Repo.all(from s in Set, distinct: true, select: s.release_id) |> Enum.each(&refresh_status/1)
  end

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

      # Tags another tool changed since: the files were read again.
      Repo.all(
        from s in Set,
          join: t in Track,
          on: t.release_id == s.release_id,
          join: f in AudioFile,
          on: f.track_id == t.id,
          where: is_nil(s.status_at) or f.inspected_at > s.status_at,
          distinct: true,
          select: s.release_id
      )
      |> Enum.each(&refresh_status/1)
    end

    :ok
  end

  @doc """
  Compares a Release's sets with their files' tags again, keeping each
  set's status. Called after measuring, after a Tag Change to the
  Release, and by the sweep when files were read again.
  """
  def refresh_status(release_id) do
    now = DateTime.utc_now(:second)

    compared_list = compared(release_id)
    copies = Map.new(compared_list, &{&1.set.id, &1.copies})
    compared = Map.new(compared_list, &{&1.set.id, &1.status})

    for set <- Repo.all(from s in Set, where: s.release_id == ^release_id) do
      status = if compared[set.id] in [:missing, :outdated, :current], do: compared[set.id]

      set
      |> Ecto.Changeset.change(status: status, status_at: now, copies: copies[set.id] || false)
      |> Repo.update!()
    end

    broadcast()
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
        on_conflict: {:replace_all_except, [:id, :inserted_at, :status, :status_at]},
        conflict_target: [:release_id, :storage_root_id, :kind]
      )
    end

    refresh_status(release_id)
    write_new_copies(release_id)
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

  ## Comparing with the tags (#97, decision 2)

  # A gain further than this from the measurement is out of date.
  @tolerance 1.0

  @doc """
  A set measured beside its files' tags: `%{set, status, files}`, where
  `status` is `:missing` (no ReplayGain, or only half), `:outdated`
  (ReplayGain 1, or a gain more than 1 dB from the measurement),
  `:current`, or `:unmeasured`; `files` has each file with what its tags
  say and what was measured.
  """
  def compare(%Set{} = set, files) do
    rows =
      for file <- files, measured = set.files[file.id] do
        %{file: file, tags: Tags.read(file), measured: measured}
      end

    status =
      cond do
        set.error || rows == [] -> :unmeasured
        Enum.any?(rows, &(is_nil(&1.tags.track_gain) or is_nil(&1.tags.album_gain))) -> :missing
        Enum.any?(rows, &soundcheck_wanted?(&1, :missing)) -> :missing
        Enum.any?(rows, &outdated?(&1, set)) -> :outdated
        true -> :current
      end

    %{set: set, status: status, files: rows}
  end

  # AAC and ALAC files' Sound Check, when it's switched on: absent, or
  # more than the tolerance from the measurement.
  defp soundcheck_wanted?(%{file: %{format: :m4a}, tags: tags, measured: measured}, how) do
    soundcheck?() and
      case {how, tags.soundcheck} do
        {:missing, nil} -> true
        {:outdated, nil} -> false
        {:outdated, gain} -> abs(gain - gain(measured["lufs"])) > @tolerance
        _ -> false
      end
  end

  defp soundcheck_wanted?(_row, _how), do: false

  defp outdated?(%{tags: tags, measured: measured} = row, set) do
    soundcheck_wanted?(row, :outdated) or tags.version == 1 or
      abs(tags.track_gain - gain(measured["lufs"])) > @tolerance or
      abs(tags.album_gain - gain(set.album_lufs)) > @tolerance
  end

  @doc """
  A Release's sets beside their files' tags, each with `copies`: whether
  it's made of Copies SongOrbit converted, which Update Copies looks after.
  """
  def compared(release_id) do
    copies = copy_ids()

    files =
      Repo.all(
        from f in AudioFile,
          join: t in Track,
          on: f.track_id == t.id,
          where: t.release_id == ^release_id and is_nil(f.missing_since),
          preload: :storage_root
      )

    for set <- for_release(release_id),
        here = Enum.filter(files, &Map.has_key?(set.files, &1.id)),
        here != [] do
      set
      |> compare(here)
      |> Map.put(:copies, Enum.all?(here, &MapSet.member?(copies, &1.id)))
    end
  end

  defp copy_ids do
    Repo.all(
      from c in SongOrbit.Conversion.CopyFile,
        where: not is_nil(c.audio_file_id),
        select: c.audio_file_id
    )
    |> MapSet.new()
  end

  @doc "Releases whose ReplayGain is missing or out of date, with how, by Release."
  def needing do
    Repo.all(
      from s in Set,
        where: s.status in [:missing, :outdated] and not s.copies,
        preload: [release: :artist]
    )
    |> Enum.group_by(& &1.release, & &1.status)
    |> Enum.map(fn {release, statuses} -> {release, Enum.uniq(statuses)} end)
    |> Enum.sort_by(fn {release, _} -> {release.artist && release.artist.name, release.title} end)
  end

  @doc "For Needs attention: Releases with no ReplayGain, and with ReplayGain out of date."
  def attention do
    needing = needing()
    missing = Enum.filter(needing, fn {_, s} -> :missing in s end) |> Enum.map(&elem(&1, 0))
    outdated = Enum.filter(needing, fn {_, s} -> :outdated in s end) |> Enum.map(&elem(&1, 0))
    %{missing: missing, outdated: outdated}
  end

  ## Writing

  @doc """
  Writes the measured ReplayGain to these Releases' files whose tags are
  missing or out of date, as one Tag Change per Release, which can be
  undone like any other. `only: :copies` writes only Copies' sets (Update
  Copies); `only: :originals` everything else.
  """
  def write(%Scope{} = scope, release_ids, opts \\ []) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      for id <- release_ids,
          release = Repo.get(SongOrbit.Catalogue.Release, id),
          entries =
            for(
              %{status: status, set: set, files: rows, copies: copies} <- compared(id),
              status in [:missing, :outdated],
              opts[:only] != :copies or copies,
              opts[:only] != :originals or not copies,
              row <- rows,
              entry = entry(row, set),
              do: entry
            ),
          entries != [] do
        record(scope, release, entries, "#{release.title}: ReplayGain")
      end

      :ok
    end
  end

  defp record(scope, release, entries, summary) do
    {:ok, _} =
      Tagging.record_change(scope, Tagging.split_writable(entries),
        kind: :replaygain,
        summary: summary,
        release_id: release.id,
        label: release.title
      )
  end

  @doc "Releases whose Copies' ReplayGain is missing or out of date (for Update Copies)."
  def copies_needing do
    Repo.all(
      from s in Set,
        where: s.status in [:missing, :outdated] and s.copies,
        preload: [:storage_root, release: :artist]
    )
    |> Enum.sort_by(&{&1.release.title, &1.storage_root.name})
  end

  # Copies made since #97, once all their Conversion's Copies are
  # scanned and measured, get their own ReplayGain as part of it: one Tag
  # Change by whoever approved the Conversion.
  defp write_new_copies(release_id) do
    alias SongOrbit.Conversion.{CopyFile, Run}

    pending =
      Repo.all(
        from c in CopyFile,
          join: r in Run,
          on: r.id == c.conversion_id,
          where: r.release_id == ^release_id and c.replaygain_pending and c.status == :done,
          preload: [conversion: :user]
      )

    compared = compared(release_id)

    for {run, copies} <- Enum.group_by(pending, & &1.conversion),
        ready?(run, compared) do
      ids = MapSet.new(copies, & &1.audio_file_id)

      entries =
        for %{set: set, files: rows} <- compared,
            row <- rows,
            MapSet.member?(ids, row.file.id),
            entry = entry(row, set),
            do: entry

      release = Repo.get(SongOrbit.Catalogue.Release, release_id)

      if (entries != [] and run.user) && release do
        scope = SongOrbit.Accounts.Scope.for_user(run.user)
        record(scope, release, entries, "#{release.title}: ReplayGain for new Copies")
      end

      Repo.update_all(
        from(c in CopyFile, where: c.id in ^Enum.map(copies, & &1.id)),
        set: [replaygain_pending: false]
      )
    end

    :ok
  end

  # Every Copy of the Conversion made, scanned and in a measured set.
  defp ready?(run, compared) do
    alias SongOrbit.Conversion.CopyFile

    copies = Repo.all(from c in CopyFile, where: c.conversion_id == ^run.id)
    measured = for %{set: set} <- compared, id <- Map.keys(set.files), into: MapSet.new(), do: id

    Enum.all?(copies, &(&1.status in [:done, :failed, :cancelled])) and
      Enum.all?(copies, &(&1.status != :done or MapSet.member?(measured, &1.audio_file_id)))
  end

  # What to write to one file; nil when its tags already say it.
  defp entry(%{file: file, measured: measured}, set) do
    %{set: wanted, delete: delete} =
      Tags.write(file, measured, %{lufs: set.album_lufs, peak: set.album_peak},
        soundcheck: soundcheck?()
      )

    current = file.tags || %{}
    set_now = Map.reject(wanted, fn {key, values} -> current[key] == values end)

    if set_now == %{} and delete == [] do
      nil
    else
      shown = fn key ->
        current
        |> Map.get(key)
        |> List.wrap()
        |> Enum.join("; ")
        |> then(&((&1 != "" && &1) || nil))
      end

      fields =
        Map.new(set_now, fn {key, values} -> {key, {shown.(key), Enum.join(values, "; ")}} end)
        |> Map.merge(Map.new(delete, &{&1, {shown.(&1), nil}}))

      %{
        file: file,
        tag_format: Profile.tag_format(file.format),
        changes: %{},
        fields: fields,
        instructions: %{set: set_now, delete: delete, notices: []},
        raw_tags: true
      }
    end
  end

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
