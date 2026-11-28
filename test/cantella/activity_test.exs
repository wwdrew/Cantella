defmodule Cantella.ActivityTest do
  use Cantella.DataCase, async: true
  use Oban.Testing, repo: Cantella.Repo

  import Cantella.AccountsFixtures

  alias Cantella.{Activity, Library}
  alias Cantella.Library.{Scan, ScanWorker}

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    admin = scope_fixture(:admin)

    {:ok, root} =
      Library.create_storage_root(admin, %{
        name: "Music #{System.unique_integer([:positive])}",
        path: dir
      })

    %{admin: admin, root: root}
  end

  defp failed_job!(root) do
    {:ok, job} =
      Oban.insert(ScanWorker.new(%{scan_id: Ecto.UUID.generate(), storage_root_id: root.id}))

    Activity.fail(job, "Doesn't exist")

    Repo.update_all(from(j in Oban.Job, where: j.id == ^job.id),
      set: [state: "discarded", discarded_at: DateTime.utc_now()]
    )

    job
  end

  test "lists a queued Scan by its label", %{admin: admin, root: root} do
    Activity.subscribe()
    {:ok, _scan} = Library.start_scan(admin, root)
    assert_receive :activity_changed

    label = "Scanning #{root.name}"

    assert {:ok, %{active: [%{label: ^label, state: :available}], recent: []}} =
             Activity.list_jobs(scope_fixture(:viewer))
  end

  test "records and broadcasts progress", %{admin: admin, root: root} do
    {:ok, _scan} = Library.start_scan(admin, root)
    [job] = all_enqueued(worker: ScanWorker)
    Activity.subscribe()

    Activity.report_progress(job, 40, 100)
    assert_receive {:progress, id, %{done: 40, total: 100}} when id == job.id
    assert {:ok, %{active: [%{progress: %{done: 40, total: 100}}]}} = Activity.list_jobs(admin)
  end

  test "Editors can retry a failed job, Viewers can't", %{root: root} do
    job = failed_job!(root)

    assert {:ok, %{recent: [%{state: :discarded, error: "Doesn't exist"}]}} =
             Activity.list_jobs(scope_fixture(:viewer))

    assert {:error, :unauthorized} = Activity.retry_job(scope_fixture(:viewer), job.id)
    assert :ok = Activity.retry_job(scope_fixture(:editor), job.id)

    assert {:ok, %{active: [%{state: :available, error: nil}]}} =
             Activity.list_jobs(scope_fixture(:viewer))

    assert {:error, :not_retryable} = Activity.retry_job(scope_fixture(:editor), job.id)
  end

  test "fails work interrupted by a restart, so it can be retried", %{admin: admin, root: root} do
    {:ok, scan} = Library.start_scan(admin, root)
    an_hour_ago = DateTime.add(DateTime.utc_now(), -3600)
    Repo.update_all(Oban.Job, set: [state: "executing", attempted_at: an_hour_ago])
    Repo.update_all(Scan, set: [status: :running, started_at: an_hour_ago])

    assert Activity.recover_interrupted(DateTime.utc_now()) == 1
    Library.fail_interrupted_scans(DateTime.utc_now())

    assert {:ok,
            %{recent: [%{state: :discarded, error: "Interrupted because Cantella restarted"}]}} =
             Activity.list_jobs(admin)

    assert %Scan{status: :failed} = Repo.reload!(scan)
    assert {:ok, _} = Library.start_scan(admin, root)
  end

  defp identify!(state \\ "available", meta \\ %{}) do
    {:ok, job} =
      Oban.insert(
        Cantella.AcoustID.Worker.new(
          %{"task" => "identify", "audio_file_id" => Ecto.UUID.generate()},
          meta: Map.put(meta, :label, "AcoustID · identify a track")
        )
      )

    finish!(job, state)
  end

  defp finish!(job, "available"), do: job

  # Times come from the database's clock, as a job's inserted_at does:
  # Postgres in Docker runs ms ahead of the app, so a job finished "now"
  # by the app's clock could look finished before its line appeared.
  defp finish!(job, state) do
    {:ok, %{rows: [[now]]}} = Repo.query("select clock_timestamp() at time zone 'UTC'")
    now = DateTime.from_naive!(now, "Etc/UTC")

    at =
      case state do
        "completed" -> [completed_at: now]
        "discarded" -> [discarded_at: now]
        "cancelled" -> [cancelled_at: now]
        "executing" -> [attempted_at: now]
        "scheduled" -> [scheduled_at: DateTime.add(now, 3600)]
      end

    Repo.update_all(from(j in Oban.Job, where: j.id == ^job.id), set: [state: state] ++ at)
    Repo.reload!(job)
  end

  describe "lines in progress" do
    test "a batch shares a line, counting finished and failed jobs since it appeared",
         %{admin: admin} do
      identify!("completed")
      identify!("discarded")
      identify!("executing")
      identify!()
      # Started by a timer: not on a line, and not counted.
      identify!("completed", %{cron: true})

      assert {:ok, [line]} = Activity.in_progress(scope_fixture(:viewer))

      assert %{
               id: "acoustid-identify",
               kind: "acoustid-identify",
               title: "Identifying tracks",
               done: 2,
               total: 4,
               failed: 1,
               running: true
             } = line

      assert {:ok, 0} = Activity.unseen_failures(admin, [line])
      assert {:ok, 1} = Activity.unseen_failures(admin, [])
    end

    test "work finished before the line appeared isn't counted" do
      old = identify!("completed")

      Repo.update_all(from(j in Oban.Job, where: j.id == ^old.id),
        set: [completed_at: DateTime.add(DateTime.utc_now(), -3600)]
      )

      identify!()

      assert {:ok, [%{done: nil, total: nil, running: false}]} =
               Activity.in_progress(scope_fixture(:viewer))
    end

    test "a job reporting its own progress has a line of its own", %{admin: admin, root: root} do
      {:ok, _scan} = Library.start_scan(admin, root)
      [job] = all_enqueued(worker: ScanWorker)
      Activity.report_progress(job, 40, 100)

      assert {:ok, [line]} = Activity.in_progress(admin)
      assert line.id == "job-#{job.id}"
      assert %{kind: "library-scan", title: "Scanning " <> _, done: 40, total: 100} = line
    end

    test "jobs started by a timer are left out" do
      identify!("available", %{cron: true})
      assert {:ok, []} = Activity.in_progress(scope_fixture(:viewer))
    end
  end

  test "failures are counted until the User has seen them", %{admin: admin, root: root} do
    failed_job!(root)
    assert {:ok, 1} = Activity.unseen_failures(admin, [])

    Activity.see_failures(admin)
    assert {:ok, 0} = Activity.unseen_failures(admin, [])
    assert {:ok, 1} = Activity.unseen_failures(scope_fixture(:editor), [])
  end

  describe "the jobs page" do
    test "filters by state and kind of work, newest first", %{root: root} do
      viewer = scope_fixture(:viewer)
      failed = failed_job!(root)
      done = identify!("completed")
      queued = identify!()

      assert {:ok, %{jobs: jobs, total: 3}} = Activity.jobs(viewer, %{})
      assert Enum.map(jobs, & &1.id) == [queued.id, done.id, failed.id]

      assert {:ok, %{jobs: [%{id: id}]}} = Activity.jobs(viewer, %{"state" => "failed"})
      assert id == failed.id

      assert {:ok, %{total: 2}} = Activity.jobs(viewer, %{"kind" => "acoustid-identify"})

      assert {:ok, %{total: 1}} =
               Activity.jobs(viewer, %{"kind" => "acoustid-identify", "state" => "queued"})

      assert {:ok, kinds} = Activity.kinds(viewer)
      assert {"acoustid-identify", "Identifying tracks"} in kinds
    end

    test "one job shows every attempt's error", %{root: root} do
      job = failed_job!(root)

      Repo.update_all(from(j in Oban.Job, where: j.id == ^job.id),
        set: [
          errors: [
            %{
              "attempt" => 1,
              "at" => "2026-11-18T13:10:00.755381Z",
              "error" => "** (RuntimeError) boom\n    lib/x.ex:1"
            }
          ]
        ]
      )

      assert {:ok, %{attempts: [attempt], error: "Doesn't exist", queue: "scans"}} =
               Activity.get_job(scope_fixture(:viewer), job.id)

      assert %{
               attempt: 1,
               message: "** (RuntimeError) boom",
               trace: "** (RuntimeError) boom\n" <> _
             } =
               attempt
    end

    test "Editors cancel, run now and retry; Viewers can't", %{root: root} do
      editor = scope_fixture(:editor)
      viewer = scope_fixture(:viewer)

      queued = identify!()
      assert {:error, :unauthorized} = Activity.cancel_job(viewer, queued.id)
      assert :ok = Activity.cancel_job(editor, queued.id)
      assert %{state: "cancelled"} = Repo.reload!(queued)
      assert {:error, :not_cancellable} = Activity.cancel_job(editor, queued.id)

      later = identify!("scheduled")
      assert {:error, :unauthorized} = Activity.run_now(viewer, later.id)
      assert :ok = Activity.run_now(editor, later.id)
      assert %{state: "available"} = Repo.reload!(later)

      failed_job!(root)
      failed_job!(root)
      assert {:ok, 2} = Activity.retry_all(editor, %{"state" => "failed"})
      assert {:ok, %{total: 0}} = Activity.jobs(viewer, %{"state" => "failed"})
    end

    test "Cancel all stops a kind of work's unfinished jobs" do
      identify!()
      identify!("scheduled")
      done = identify!("completed")

      assert {:ok, 2} = Activity.cancel_kind(scope_fixture(:editor), "acoustid-identify")
      assert {:ok, %{total: 2}} = Activity.jobs(scope_fixture(:viewer), %{"state" => "cancelled"})
      assert %{state: "completed"} = Repo.reload!(done)
    end
  end

  describe "a very long queue" do
    # The drawer is built for every page and every change, so it can't grow
    # with the queue: a first scan once queued ~100,000 jobs and froze it.
    test "is one line, counted without loading the jobs", %{admin: admin} do
      now = DateTime.utc_now()

      rows =
        for n <- 1..20_000 do
          %{
            worker: "Cantella.Discogs.Worker",
            queue: "discogs",
            state: "available",
            args: %{"task" => "match_edition", "release_id" => "r-#{n}"},
            meta: %{"label" => "Discogs · find the edition"},
            max_attempts: 5,
            inserted_at: now,
            scheduled_at: now
          }
        end

      rows |> Enum.chunk_every(5000) |> Enum.each(&Repo.insert_all(Oban.Job, &1))

      {micros, {:ok, lines}} = :timer.tc(fn -> Activity.in_progress(admin) end)

      assert [%{unfinished: 20_000, title: "Matching editions on Discogs"}] = lines
      assert micros < 1_000_000
      assert {:ok, 0} = Activity.unseen_failures(admin, lines)
    end
  end
end
