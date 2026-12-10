defmodule CantellaWeb.ActivityLiveTest do
  use CantellaWeb.ConnCase, async: true

  import Ecto.Query
  import Phoenix.LiveViewTest

  alias Cantella.{Activity, Library, Repo}
  alias Cantella.Library.ScanWorker

  @moduletag :tmp_dir

  defp drawer(view), do: find_live_child(view, "activity")

  # The drawer redraws a moment after jobs change.
  defp redraw(view) do
    send(drawer(view).pid, :reload)
    render(drawer(view))
  end

  defp identify!(state \\ "available") do
    {:ok, job} =
      Oban.insert(
        Cantella.AcoustID.Worker.new(
          %{"task" => "identify", "audio_file_id" => Ecto.UUID.generate()},
          meta: %{label: "AcoustID · identify a track"}
        )
      )

    now = DateTime.utc_now()

    changes =
      case state do
        "available" -> []
        "completed" -> [state: state, completed_at: now]
        "discarded" -> [state: state, discarded_at: now]
        "retryable" -> [state: state, scheduled_at: DateTime.add(now, 600)]
      end

    if changes != [],
      do: Repo.update_all(from(j in Oban.Job, where: j.id == ^job.id), set: changes)

    job
  end

  defp failed_scan!(dir) do
    admin = Cantella.AccountsFixtures.scope_fixture(:admin)

    {:ok, root} =
      Library.create_storage_root(admin, %{
        name: "Music #{System.unique_integer([:positive])}",
        path: dir
      })

    {:ok, job} =
      Oban.insert(
        ScanWorker.new(%{scan_id: Ecto.UUID.generate(), storage_root_id: root.id},
          meta: %{label: "Scanning Music"}
        )
      )

    Activity.fail(job, "Doesn't exist")

    Repo.update_all(from(j in Oban.Job, where: j.id == ^job.id),
      set: [state: "discarded", discarded_at: DateTime.utc_now()]
    )

    job
  end

  describe "the drawer" do
    setup :log_in_admin

    test "says nothing is running, and links to the page", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/library/files")

      assert has_element?(
               drawer(view),
               ~s(#activity-summary[data-busy="false"]),
               "Nothing running"
             )

      assert has_element?(drawer(view), ~s(a[href="/activity"]))
      refute has_element?(drawer(view), "#activity-panel")
      assert has_element?(view, "h1", "Files")
    end

    test "closed, counts jobs in progress; open, a bar per thing, gone once done",
         %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/")
      render_async(view, 5_000)

      identify!("completed")
      job = identify!()
      identify!("retryable")
      redraw(view)

      assert has_element?(drawer(view), "#activity-summary", "2 jobs in progress")
      refute has_element?(drawer(view), "#activity-line-acoustid-identify")

      drawer(view) |> element("#activity-toggle") |> render_click()
      assert has_element?(drawer(view), "#activity-line-acoustid-identify", "Identifying tracks")
      assert has_element?(drawer(view), "#activity-line-acoustid-identify", "1/3 · 33%")
      refute has_element?(drawer(view), "#activity-idle")

      Repo.update_all(
        from(j in Oban.Job, where: j.worker == "Cantella.AcoustID.Worker" and j.id >= ^job.id),
        set: [state: "completed", completed_at: DateTime.utc_now()]
      )

      redraw(view)

      assert has_element?(
               drawer(view),
               ~s(#activity-line-acoustid-identify[data-finished="true"]),
               "3/3 · 100%"
             )

      send(drawer(view).pid, {:forget, "acoustid-identify"})
      refute has_element?(drawer(view), "#activity-line-acoustid-identify")
      assert has_element?(drawer(view), "#activity-panel", "Nothing running.")
      assert has_element?(drawer(view), "#activity-summary", "Nothing running")
    end

    test "counts failures in red until they're dismissed", %{conn: conn, tmp_dir: dir} do
      failed_scan!(dir)
      {:ok, view, _html} = live(conn, ~p"/")
      render_async(view, 5_000)

      assert has_element?(drawer(view), "#activity-failures", "1 job failed. See Activity & Jobs")
      assert has_element?(drawer(view), ~s(#activity-failures a[href="/activity?state=failed"]))

      drawer(view) |> element("#activity-failures-dismiss") |> render_click()
      refute has_element?(drawer(view), "#activity-failures")
    end
  end

  describe "the Activity & Jobs page" do
    test "opening the failures counts as seeing them", %{tmp_dir: dir} = context do
      %{conn: conn} = log_in_viewer(context)
      job = failed_scan!(dir)

      {:ok, view, _html} = live(conn, ~p"/activity?state=failed")
      assert has_element?(view, "#job-#{job.id}", "Doesn't exist")
      refute has_element?(view, "#retry-all")

      redraw(view)
      refute has_element?(drawer(view), "#activity-failures")
    end

    test "lists jobs with filters and opens one in a side panel", %{tmp_dir: dir} = context do
      %{conn: conn} = log_in_viewer(context)
      failed = failed_scan!(dir)
      queued = identify!()

      {:ok, view, _html} = live(conn, ~p"/activity")
      assert has_element?(view, "#in-progress-acoustid-identify", "Identifying tracks")
      assert has_element?(view, "#job-#{failed.id}")
      assert has_element?(view, "#job-#{queued.id}")

      view |> form("#job-filters", %{state: "", kind: "acoustid-identify"}) |> render_change()
      assert_patch(view, ~p"/activity?kind=acoustid-identify")
      refute has_element?(view, "#job-#{failed.id}")

      {:ok, view, _html} = live(conn, ~p"/activity?job=#{failed.id}")
      assert has_element?(view, "#job-detail", "Scanning Music")
      assert has_element?(view, "#job-error", "Doesn't exist")
      refute has_element?(view, "#job-retry")
    end

    test "Editors retry, run now and cancel", %{tmp_dir: dir} = context do
      %{conn: conn} = log_in_editor(context)
      failed = failed_scan!(dir)
      waiting = identify!("retryable")

      {:ok, view, _html} = live(conn, ~p"/activity?job=#{waiting.id}")
      assert has_element?(view, "#job-next-run")
      view |> element("#job-run-now") |> render_click()
      assert %{state: "available"} = Repo.reload!(waiting)

      view |> element("#cancel-kind-acoustid-identify") |> render_click()
      assert %{state: "cancelled"} = Repo.reload!(waiting)

      {:ok, view, _html} = live(conn, ~p"/activity?state=failed")
      view |> element("#retry-all") |> render_click()
      assert %{state: "available"} = Repo.reload!(failed)
    end
  end
end
