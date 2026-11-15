defmodule SongOrbitWeb.ActivityLiveTest do
  use SongOrbitWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias SongOrbit.{Activity, Library}
  alias SongOrbit.Library.ScanWorker

  @moduletag :tmp_dir

  defp drawer(view), do: find_live_child(view, "activity")

  describe "as an Admin" do
    setup :log_in_admin

    test "opens in place and follows a Scan live", %{conn: conn, scope: scope, tmp_dir: dir} do
      {:ok, view, _html} = live(conn, ~p"/library/files")

      assert has_element?(
               drawer(view),
               ~s(#activity-summary[data-status="idle"]),
               "No jobs running"
             )

      drawer(view) |> element("#activity-toggle") |> render_click()
      assert has_element?(drawer(view), "#activity-panel", "No background jobs yet.")
      assert has_element?(view, "h1", "Files")

      {:ok, root} =
        Library.create_storage_root(scope, %{
          name: "Music #{System.unique_integer([:positive])}",
          path: dir
        })

      {:ok, _scan} = Library.start_scan(scope, root)
      assert has_element?(drawer(view), "#activity-summary", "1 queued")
      assert has_element?(drawer(view), "#activity-panel", "Scan Music")
    end
  end

  describe "a failed job" do
    setup %{conn: conn, tmp_dir: dir} do
      admin = SongOrbit.AccountsFixtures.scope_fixture(:admin)

      {:ok, root} =
        Library.create_storage_root(admin, %{
          name: "Music #{System.unique_integer([:positive])}",
          path: dir
        })

      {:ok, job} =
        Oban.insert(
          ScanWorker.new(%{scan_id: Ecto.UUID.generate(), storage_root_id: root.id},
            meta: %{label: "Scan Music"}
          )
        )

      Activity.fail(job, "Doesn't exist")

      SongOrbit.Repo.update_all(Oban.Job,
        set: [state: "discarded", discarded_at: DateTime.utc_now()]
      )

      %{conn: conn, job: job}
    end

    test "shows the error and can be retried by an Editor", %{conn: conn, job: job} = context do
      %{conn: conn} = log_in_editor(Map.put(context, :conn, conn))
      {:ok, view, _html} = live(conn, ~p"/")

      assert has_element?(
               drawer(view),
               ~s(#activity-summary[data-status="failed"]),
               "1 job failed"
             )

      drawer(view) |> element("#activity-toggle") |> render_click()
      assert has_element?(drawer(view), "#job-#{job.id}", "Doesn't exist")

      drawer(view) |> element("#retry-job-#{job.id}") |> render_click()
      assert has_element?(drawer(view), ~s(#job-#{job.id}[data-state="available"]))
    end

    test "has no retry button for a Viewer", %{conn: conn, job: job} = context do
      %{conn: conn} = log_in_viewer(Map.put(context, :conn, conn))
      {:ok, view, _html} = live(conn, ~p"/")
      drawer(view) |> element("#activity-toggle") |> render_click()

      assert has_element?(drawer(view), "#job-#{job.id}")
      refute has_element?(drawer(view), "#retry-job-#{job.id}")
    end
  end
end
