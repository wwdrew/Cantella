defmodule Cantella.RipLogs do
  @moduledoc """
  Rip logs (#22): the EAC, XLD, whipper and dBpoweramp logs in a Release's folders,
  read (`Parser`), and each placed on the disc whose files it describes,
  by its contents (`Placement`), never its name. Several discs can share a
  folder. A Release's logs are read again when they or its lossless files
  change.

  What a log says went wrong (read errors, Test and Copy disagreeing, a
  log edited since) shows in Needs attention. Nothing is written to files.
  Changes are broadcast on the `"rip_logs"` topic.
  """

  import Ecto.Query

  alias Cantella.{Authorization, Repo}
  alias Cantella.Accounts.Scope
  alias Cantella.Library.AudioFile

  alias Cantella.RipLogs.{
    Check,
    Checking,
    Databases,
    Log,
    Lookup,
    Results,
    Settings,
    Verification,
    Verifier,
    VerifyWorker,
    Worker
  }

  @topic "rip_logs"

  def subscribe, do: Cantella.Events.subscribe(@topic)
  def broadcast, do: Cantella.Events.broadcast(@topic, {:rip_logs, :changed})

  ## Queueing

  @doc "At startup: sets how many checks run at once, and looks for logs never read, or changed since."
  def start do
    Settings.apply_concurrency()
    if Settings.migrated?(), do: queue_sweep()
    :ok
  end

  ## Settings (#22, slice 3)

  defdelegate audit_days(), to: Settings
  defdelegate set_audit_days(scope, days), to: Settings
  defdelegate concurrency(), to: Settings
  defdelegate set_concurrency(scope, n), to: Settings
  defdelegate database_on?(database), to: Settings
  defdelegate set_database(scope, database, on), to: Settings
  defdelegate apply_concurrency(), to: Settings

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

  @doc "An Editor's \"Verify now\": every file of a Release checked against its logs."
  def verify_now(%Scope{} = scope, release_id) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         do: queue_verify(release_id, force: true)
  end

  @doc "An Editor's \"Read again\": a Release's logs read again."
  def read_again(%Scope{} = scope, release_id) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         do: queue_check(release_id)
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

      Cantella.Integrity.check_all(scope)
    end
  end

  @doc false
  def verify(release_id, opts) do
    :ok = Verifier.verify_release(release_id, opts)
    queue_lookup(release_id)
    broadcast()
    :ok
  end

  @doc "Asks AccurateRip and CTDB about a Release's discs soon, if their answers are due."
  def queue_lookup(release_id) do
    if Enum.any?(~w(accuraterip ctdb), &database_on?/1) do
      Oban.insert(
        Worker.new(%{"task" => "lookup", "release_id" => release_id},
          meta: %{label: "Rip databases"}
        )
      )
    end

    :ok
  end

  @doc false
  def perform(%{"task" => "sweep"}), do: sweep()
  def perform(%{"task" => "audit"}), do: audit()
  def perform(%{"task" => "lookup", "release_id" => id}), do: lookup(id)
  def perform(%{"task" => "check", "release_id" => id}), do: check(id)

  # Releases whose logs or lossless files changed since they were read.
  defp sweep do
    seen = Map.new(Repo.all(Check), &{&1.release_id, &1.listing})
    by_release = Enum.group_by(Checking.lossless_files(), & &1.release_id)

    changed =
      by_release
      |> Enum.filter(fn {release_id, files} -> Checking.listing(files) != seen[release_id] end)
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
    case Settings.audit_days() do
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

  ## AccurateRip and CTDB (#22, slice 4)

  @doc "A placed log's disc as the databases know it, or nil without a table of contents."
  def lookup_key(%Log{toc: [_ | _] = toc, audio_tracks: count}),
    do: toc |> Databases.ctdb_toc(count) |> Enum.join(":")

  def lookup_key(_log), do: nil

  # Each of the Release's discs asked about, unless answered recently:
  # within the audit's interval, or a day for a database that didn't
  # answer.
  defp lookup(release_id) do
    logs =
      Repo.all(from l in Log, where: l.release_id == ^release_id and not is_nil(l.disc_number))
      |> Enum.filter(&lookup_key/1)
      |> Enum.uniq_by(&lookup_key/1)

    for log <- logs, key = lookup_key(log), due_lookup?(Repo.get(Lookup, key)) do
      now = DateTime.utc_now(:second)

      Repo.insert_all(
        Lookup,
        [
          %{
            toc: key,
            accuraterip:
              ask("accuraterip", "submissions", fn ->
                Databases.accuraterip(log.toc, log.audio_tracks)
              end),
            ctdb: ask("ctdb", "entries", fn -> Databases.ctdb(log.toc, log.audio_tracks) end),
            fetched_at: now,
            inserted_at: now,
            updated_at: now
          }
        ],
        on_conflict: {:replace, [:accuraterip, :ctdb, :fetched_at, :updated_at]},
        conflict_target: :toc
      )
    end

    for log <- logs, lookup = Repo.get(Lookup, lookup_key(log)), do: search_offsets(log, lookup)

    broadcast()
    :ok
  end

  # CTDB entries this rip doesn't match at its own offset are searched at
  # every other within reach (#108), once per answer; each file keeps its
  # CRC at the offsets found, which `Accuracy` matches against.
  defp search_offsets(
         %Log{} = log,
         %Lookup{ctdb: %{"status" => "found", "entries" => entries}} = lookup
       ) do
    alias Cantella.RipLogs.OffsetSearch

    marker = "#{lookup.toc}@#{DateTime.to_iso8601(lookup.fetched_at)}"
    count = log.audio_tracks || length(log.toc)

    by_position =
      for t <- log.tracks,
          is_integer(t["position"]),
          [id | _] <- [t["audio_file_ids"] || []],
          into: %{},
          do: {t["position"], id}

    ids = for p <- 1..count, do: by_position[p]

    verifications =
      Repo.all(from v in Verification, where: v.audio_file_id in ^Enum.reject(ids, &is_nil/1))
      |> Map.new(&{&1.audio_file_id, &1})

    comparable =
      Enum.filter(entries, &(&1["stride"] == 5880 and length(&1["track_crcs"]) == count))

    ours = Enum.map(ids, &(verifications[&1] && verifications[&1].computed["ctdb_crc"]))

    cond do
      Enum.any?(ids, &is_nil(verifications[&1])) ->
        :ok

      Enum.all?(Map.values(verifications), &(&1.computed["ctdb_searched"] == marker)) ->
        :ok

      true ->
        unmatched = Enum.reject(comparable, &(&1["track_crcs"] == ours))

        shifted =
          if unmatched == [] do
            Enum.map(ids, fn _ -> [] end)
          else
            files =
              Repo.all(from f in AudioFile, where: f.id in ^ids, preload: :storage_root)
              |> Map.new(&{&1.id, &1})

            tracks =
              for id <- ids,
                  file = files[id],
                  path = Path.join(file.storage_root.path, file.relative_path) do
                samples = Cantella.Media.FFprobe.samples(path)

                case samples &&
                       Verifier.decode(path, OffsetSearch.new(samples), &OffsetSearch.update/2) do
                  {:ok, state} -> OffsetSearch.finish(state)
                  _ -> nil
                end
              end

            if Enum.any?(tracks, &is_nil/1) or length(tracks) != count do
              Enum.map(ids, fn _ -> [] end)
            else
              found =
                for entry <- unmatched,
                    {k, _} <- [OffsetSearch.best_offset(tracks, entry["track_crcs"])],
                    uniq: true,
                    do: k

              per_offset = for k <- found, do: {k, OffsetSearch.shifted(tracks, k)}

              for i <- 0..(count - 1) do
                for {k, crcs} <- per_offset,
                    crc = Enum.at(crcs, i),
                    do: %{"offset" => k, "crc" => crc}
              end
            end
          end

        for {id, list} <- Enum.zip(ids, shifted), v = verifications[id] do
          v
          |> Ecto.Changeset.change(
            computed: Map.merge(v.computed, %{"ctdb_shifted" => list, "ctdb_searched" => marker})
          )
          |> Repo.update!()
        end

        :ok
    end
  end

  defp search_offsets(_log, _lookup), do: :ok

  defp due_lookup?(nil), do: true

  defp due_lookup?(%Lookup{} = lookup) do
    age = DateTime.diff(DateTime.utc_now(), lookup.fetched_at, :day)
    days = if Settings.audit_days() == 0, do: 30, else: Settings.audit_days()
    answers = %{"accuraterip" => lookup.accuraterip, "ctdb" => lookup.ctdb}

    age >= days or
      Enum.any?(answers, fn {_, a} -> a["status"] == "unavailable" and age >= 1 end) or
      Enum.any?(answers, fn {db, a} -> a["status"] == "off" and Settings.database_on?(db) end)
  end

  defp ask(database, key, fun) do
    if Settings.database_on?(database) do
      case fun.() do
        {:ok, found} -> %{"status" => "found", key => found}
        {:error, :not_found} -> %{"status" => "not_found"}
        {:error, _} -> %{"status" => "unavailable"}
      end
    else
      %{"status" => "off"}
    end
  end

  @doc "What AccurateRip and CTDB said of a Release's discs, by lookup key."
  ## Reading a Release's logs

  defdelegate check(release_id), to: Checking
  defdelegate problems(session), to: Checking

  ## Reading results

  defdelegate lookups(release_id), to: Results
  defdelegate accuracy(log, track, verification, lookups), to: Results
  defdelegate file_accuracy(verification), to: Results
  defdelegate disagreements(), to: Results
  defdelegate for_release(release_id), to: Results
  defdelegate verifications(release_id), to: Results
  defdelegate verification(audio_file_id), to: Results
  defdelegate mismatches(), to: Results
  defdelegate unread(), to: Results
  defdelegate with_problems(), to: Results
  defdelegate attention(), to: Results
end
