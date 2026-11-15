defmodule SongOrbit.ActivityTest do
  use SongOrbit.DataCase, async: true
  use Oban.Testing, repo: SongOrbit.Repo

  import SongOrbit.AccountsFixtures

  alias SongOrbit.{Activity, Library}
  alias SongOrbit.Library.{Scan, ScanWorker}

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

    label = "Scan #{root.name}"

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
            %{recent: [%{state: :discarded, error: "Interrupted because SongOrbit restarted"}]}} =
             Activity.list_jobs(admin)

    assert %Scan{status: :failed} = Repo.reload!(scan)
    assert {:ok, _} = Library.start_scan(admin, root)
  end
end
