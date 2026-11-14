defmodule SongOrbitWeb.Settings.StorageRootsLiveTest do
  use SongOrbitWeb.ConnCase, async: true
  use Oban.Testing, repo: SongOrbit.Repo

  import Phoenix.LiveViewTest
  import SongOrbit.AudioFixtures

  alias SongOrbit.{Library, Repo}
  alias SongOrbit.Library.StorageRoot

  @moduletag :tmp_dir

  describe "as an Admin" do
    setup :log_in_admin

    test "adds a root and shows its status", %{conn: conn, tmp_dir: dir} do
      {:ok, view, _html} = live(conn, ~p"/settings/storage-roots")

      view |> form("#new-root-form", storage_root: %{name: "Music", path: dir}) |> render_submit()

      root = Repo.get_by!(StorageRoot, path: dir)
      render_async(view)
      assert has_element?(view, ~s(#status-#{root.id}[data-status="ok"]))
    end

    test "shows why a path was rejected", %{conn: conn, tmp_dir: dir} do
      {:ok, view, _html} = live(conn, ~p"/settings/storage-roots")

      html =
        view
        |> form("#new-root-form", storage_root: %{name: "Music", path: Path.join(dir, "missing")})
        |> render_submit()

      assert html =~ "Doesn&#39;t exist"
      refute Repo.exists?(StorageRoot)
    end

    test "won't use SongOrbit's own data folder", %{conn: conn} do
      data_dir = Application.fetch_env!(:song_orbit, :data_dir)
      File.mkdir_p!(data_dir)
      {:ok, view, _html} = live(conn, ~p"/settings/storage-roots")

      html =
        view
        |> form("#new-root-form", storage_root: %{name: "Data", path: data_dir})
        |> render_submit()

      assert html =~ "overlaps SongOrbit&#39;s own data folder"
      refute Repo.exists?(StorageRoot)
    end

    test "flags a read-only root", %{conn: conn, tmp_dir: dir, scope: scope} do
      {:ok, root} = Library.create_storage_root(scope, %{name: "Archive", path: dir})
      File.chmod!(dir, 0o555)
      on_exit(fn -> File.chmod(dir, 0o755) end)

      {:ok, view, _html} = live(conn, ~p"/settings/storage-roots")
      render_async(view)
      assert has_element?(view, ~s(#status-#{root.id}[data-status="read_only"]))
    end

    test "sets how often a root is rescanned", %{conn: conn, tmp_dir: dir, scope: scope} do
      {:ok, root} = Library.create_storage_root(scope, %{name: "Music", path: dir})
      {:ok, view, _html} = live(conn, ~p"/settings/storage-roots")
      assert has_element?(view, ~s(#rescan-interval-#{root.id} option[value="360"][selected]))

      view |> form("#rescan-#{root.id}", root: %{rescan_interval: ""}) |> render_change()
      assert Repo.reload!(root).rescan_interval == nil

      view |> form("#rescan-#{root.id}", root: %{rescan_interval: "1440"}) |> render_change()
      assert Repo.reload!(root).rescan_interval == 1440
    end

    test "renames and removes a root", %{conn: conn, tmp_dir: dir, scope: scope} do
      {:ok, root} = Library.create_storage_root(scope, %{name: "Music", path: dir})
      {:ok, view, _html} = live(conn, ~p"/settings/storage-roots")

      view |> element("#start-rename-#{root.id}") |> render_click()
      view |> form("#rename-#{root.id}", root: %{name: "NAS"}) |> render_submit()
      assert Repo.reload!(root).name == "NAS"

      view |> element("#remove-#{root.id}") |> render_click()
      refute Repo.reload(root)
      refute has_element?(view, "#roots-#{root.id}")

      # The folder check started on page load mustn't bring it back.
      render_async(view)
      refute has_element?(view, "#roots-#{root.id}")
    end
  end

  describe "scanning" do
    setup :log_in_admin

    test "scans a root and shows the result live", %{conn: conn, tmp_dir: dir, scope: scope} do
      audio_file!(Path.join(dir, "Low/01 Speed of Life.flac"))
      audio_file!(Path.join(dir, "Low/02 Breaking Glass.mp3"))
      File.mkdir_p!(Path.join(dir, "Locked"))
      File.chmod!(Path.join(dir, "Locked"), 0o000)
      on_exit(fn -> File.chmod(Path.join(dir, "Locked"), 0o755) end)

      {:ok, root} = Library.create_storage_root(scope, %{name: "Music", path: dir})
      {:ok, view, _html} = live(conn, ~p"/settings/storage-roots")
      assert has_element?(view, "#scan-#{root.id}", "Never scanned")

      view |> element("#scan-now-#{root.id}") |> render_click()
      assert has_element?(view, ~s(#scan-#{root.id}[data-status="queued"]))
      assert has_element?(view, "#scan-now-#{root.id}[disabled]")

      Oban.drain_queue(queue: :scans)
      assert has_element?(view, "#scan-#{root.id}", "2 Audio Files")

      view |> element("#toggle-problems-#{root.id}") |> render_click()
      assert has_element?(view, "#problems-#{root.id}", "Locked")
    end
  end

  describe "browsing for a path" do
    setup :log_in_admin

    test "picks a folder without typing it", %{conn: conn, tmp_dir: dir} do
      File.mkdir_p!(Path.join(dir, "Blackjazz"))
      File.mkdir_p!(Path.join(dir, "Bowie"))
      {:ok, view, _html} = live(conn, ~p"/settings/storage-roots")

      view |> form("#new-root-form", storage_root: %{path: dir}) |> render_change()
      view |> element("#browse-path") |> render_click()
      assert render_async(view) =~ "Blackjazz"

      bowie = Path.join(dir, "Bowie")
      view |> element(~s(#folder-browser button[phx-value-path="#{bowie}"])) |> render_click()
      render_async(view)
      assert has_element?(view, "#folder-browser", "No folders in here.")

      view |> element("#use-folder") |> render_click()
      refute has_element?(view, "#folder-browser")

      assert has_element?(
               view,
               ~s(#new-root-form input[name="storage_root[path]"][value="#{bowie}"])
             )

      assert has_element?(
               view,
               ~s(#new-root-form input[name="storage_root[name]"][value="Bowie"])
             )
    end

    test "goes up a level and shows unreadable folders", %{conn: conn, tmp_dir: dir} do
      {:ok, view, _html} = live(conn, ~p"/settings/storage-roots")
      missing = Path.join(dir, "missing")

      view |> form("#new-root-form", storage_root: %{path: missing}) |> render_change()
      view |> element("#browse-path") |> render_click()
      render_async(view)
      assert has_element?(view, "#folder-error", "Doesn't exist")
      assert has_element?(view, "#use-folder[disabled]")

      view |> element("#folder-up") |> render_click()
      render_async(view)
      refute has_element?(view, "#folder-error")
      assert has_element?(view, "#folder-crumbs", Path.basename(dir))
    end
  end

  describe "as an Editor" do
    setup :log_in_editor

    test "can't open the page", %{conn: conn} do
      assert {:error, {:redirect, %{to: "/"}}} = live(conn, ~p"/settings/storage-roots")
    end
  end
end
