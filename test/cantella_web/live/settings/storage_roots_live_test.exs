defmodule CantellaWeb.Settings.StorageRootsLiveTest do
  # Writes settings or Storage Roots other tests also write: run alone, or the
  # unique indexes deadlock.
  use CantellaWeb.ConnCase, async: false
  use Oban.Testing, repo: Cantella.Repo

  import Phoenix.LiveViewTest
  import Cantella.AudioFixtures

  alias Cantella.{GatedStorageCheck, Library, Repo}
  alias Cantella.Library.StorageRoot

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

    test "won't use Cantella's own data folder", %{conn: conn} do
      data_dir = Application.fetch_env!(:cantella, :data_dir)
      File.mkdir_p!(data_dir)
      {:ok, view, _html} = live(conn, ~p"/settings/storage-roots")

      html =
        view
        |> form("#new-root-form", storage_root: %{name: "Data", path: data_dir})
        |> render_submit()

      assert html =~ "overlaps Cantella&#39;s own data folder"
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
      assert Repo.reload!(root).detached_at
      refute has_element?(view, "#roots-#{root.id}")
      assert has_element?(view, "#removed-#{root.id}", "NAS")
    end

    test "a folder check finishing after removal doesn't bring the root back", %{
      conn: conn,
      tmp_dir: dir,
      scope: scope
    } do
      {:ok, root} = Library.create_storage_root(scope, %{name: "Music", path: dir})
      GatedStorageCheck.hold(root.path)
      {:ok, view, _html} = live(conn, ~p"/settings/storage-roots")
      checker = GatedStorageCheck.await_check(root.path)

      # Removed while its check is still running; the check is cancelled.
      view |> element("#remove-#{root.id}") |> render_click()
      GatedStorageCheck.release(checker)
      render_async(view)

      refute has_element?(view, "#roots-#{root.id}")
    end

    test "a folder check finishing after a rename shows the new name", %{
      conn: conn,
      tmp_dir: dir,
      scope: scope
    } do
      {:ok, root} = Library.create_storage_root(scope, %{name: "Music", path: dir})
      GatedStorageCheck.hold(root.path)
      {:ok, view, _html} = live(conn, ~p"/settings/storage-roots")
      checker = GatedStorageCheck.await_check(root.path)

      {:ok, _} = Library.rename_storage_root(scope, root, %{name: "NAS"})
      GatedStorageCheck.release(checker)
      render_async(view)

      assert has_element?(view, "#roots-#{root.id}", "NAS")
      refute has_element?(view, "#roots-#{root.id}", "Music")
    end

    test "keeps up with changes made in another session", %{
      conn: conn,
      tmp_dir: dir,
      scope: scope
    } do
      {:ok, root} = Library.create_storage_root(scope, %{name: "Music", path: dir})
      {:ok, view, _html} = live(conn, ~p"/settings/storage-roots")

      {:ok, _} = Library.rename_storage_root(scope, root, %{name: "NAS"})
      assert has_element?(view, "#roots-#{root.id}", "NAS")

      {:ok, _} = Library.remove_storage_root(scope, root)
      refute has_element?(view, "#roots-#{root.id}")
      assert has_element?(view, "#removed-#{root.id}")
    end

    test "acting on a root another session removed is harmless", %{
      conn: conn,
      tmp_dir: dir,
      scope: scope
    } do
      {:ok, root} = Library.create_storage_root(scope, %{name: "Music", path: dir})
      {:ok, view, _html} = live(conn, ~p"/settings/storage-roots")

      # Simulates a click that was already on its way.
      {:ok, _} = Library.remove_storage_root(scope, root)
      render_click(view, "remove", %{"id" => root.id})
      assert render_click(view, "scan", %{"id" => root.id}) =~ "That Storage Root was removed"
      refute has_element?(view, "#roots-#{root.id}")
    end

    test "forgets a removed root only when its name is typed", %{
      conn: conn,
      tmp_dir: dir,
      scope: scope
    } do
      {:ok, root} = Library.create_storage_root(scope, %{name: "Music", path: dir})
      {:ok, _} = Library.remove_storage_root(scope, root)
      {:ok, view, _html} = live(conn, ~p"/settings/storage-roots")

      assert view |> form("#forget-#{root.id}", name: "music") |> render_submit() =~
               "exactly to forget it"

      assert Repo.reload(root)

      view |> form("#forget-#{root.id}", name: "Music") |> render_submit()
      refute Repo.reload(root)
      refute has_element?(view, "#removed-roots")
    end

    test "adding a removed root's folder again re-attaches it and scans", %{
      conn: conn,
      tmp_dir: dir,
      scope: scope
    } do
      {:ok, root} = Library.create_storage_root(scope, %{name: "Music", path: dir})
      {:ok, _} = Library.remove_storage_root(scope, root)
      {:ok, view, _html} = live(conn, ~p"/settings/storage-roots")

      html =
        view
        |> form("#new-root-form", storage_root: %{name: "Music again", path: dir})
        |> render_submit()

      assert html =~ "Re-attached Music again"
      assert has_element?(view, "#roots-#{root.id}", "Music again")
      refute has_element?(view, "#removed-roots")
      assert_enqueued(worker: Cantella.Library.ScanWorker, args: %{storage_root_id: root.id})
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

  describe "files in the wrong root" do
    setup :log_in_admin

    setup %{tmp_dir: dir, scope: admin} do
      masters = Path.join(dir, "masters")
      lossy = Path.join(dir, "lossy")
      Enum.each([masters, lossy], &File.mkdir_p!/1)
      :ok = Cantella.Settings.put("recycle_bin_path", Path.join(dir, "bin"))

      {:ok, masters_root} = Library.create_storage_root(admin, %{name: "Masters", path: masters})
      {:ok, lossy_root} = Library.create_storage_root(admin, %{name: "Lossy", path: lossy})
      {:ok, masters_root} = Library.change_holds(admin, masters_root, %{holds: "lossless"})

      audio_file!(Path.join(masters, "Vulgar/1.mp3"),
        tags: %{"album" => "Vulgar", "album_artist" => "Pantera", "title" => "A New Level"},
        seconds: 0.1
      )

      {:ok, _} = Library.start_scan(admin, masters_root)
      Oban.drain_queue(queue: :scans)
      Oban.drain_queue(queue: :inspect)
      Oban.drain_queue(queue: :catalogue)

      %{masters: masters_root, lossy: lossy_root}
    end

    test "names the files that aren't in a Release", %{conn: conn, masters: masters} do
      audio_file!(Path.join(masters.path, "Loose/clip.mp3"), tags: %{}, seconds: 0.1)
      {:ok, _} = Library.start_scan(Cantella.AccountsFixtures.scope_fixture(:admin), masters)
      Oban.drain_queue(queue: :scans)
      Oban.drain_queue(queue: :inspect)
      Oban.drain_queue(queue: :catalogue)

      {:ok, view, _html} = live(conn, ~p"/settings/storage-roots")

      assert has_element?(view, "#loose-#{masters.id} a", "Loose/clip.mp3")
    end

    test "warns when no other root holds that kind", %{conn: conn, masters: masters, lossy: lossy} do
      {:ok, _} =
        Library.change_holds(Cantella.AccountsFixtures.scope_fixture(), lossy, %{
          holds: "lossless"
        })

      {:ok, view, _html} = live(conn, ~p"/settings/storage-roots")

      assert has_element?(view, "#misplaced-#{masters.id}", "1 lossy file")

      assert has_element?(
               view,
               "#no-destination-#{masters.id}",
               "No other Storage Root holds lossy"
             )

      refute has_element?(view, "#misplaced select")
    end

    test "previews a move, then queues it", %{conn: conn, masters: masters, lossy: lossy} do
      {:ok, view, _html} = live(conn, ~p"/settings/storage-roots")
      release = Repo.get_by!(Cantella.Catalogue.Release, title: "Vulgar")

      refute has_element?(view, "#no-destination-#{masters.id}")

      view
      |> form("#plan-move-#{masters.id}-#{release.id}", %{to: lossy.id})
      |> render_submit()

      assert has_element?(view, "#move-preview", "Vulgar/1.mp3")

      view |> form("#confirm-move") |> render_submit()

      assert_enqueued(
        worker: Cantella.Library.RootMoveWorker,
        args: %{"release_id" => release.id}
      )

      refute has_element?(view, "#move-preview")
    end

    test "selects Releases and moves them all at once", %{
      conn: conn,
      masters: masters,
      lossy: lossy
    } do
      {:ok, view, _html} = live(conn, ~p"/settings/storage-roots")
      release = Repo.get_by!(Cantella.Catalogue.Release, title: "Vulgar")

      view |> element("#select-mode-#{masters.id}") |> render_click()
      assert has_element?(view, "#bulk-stats-#{masters.id}", "0 of 1 Releases selected")
      assert has_element?(view, "#bulk-preview-#{masters.id}[disabled]")

      view |> element("#tick-all-#{masters.id}") |> render_click()
      assert has_element?(view, "#bulk-stats-#{masters.id}", "1 of 1 Releases selected")

      view |> form("#bulk-plan-#{masters.id}", %{to: lossy.id}) |> render_submit()
      assert has_element?(view, "#bulk-confirm-panel", "Move 1 Release")

      view |> form("#bulk-confirm") |> render_submit()
      _ = render_async(view)

      assert_enqueued(
        worker: Cantella.Library.RootMoveWorker,
        args: %{"release_id" => release.id}
      )
    end

    test "can cancel a preview", %{conn: conn, masters: masters, lossy: lossy} do
      {:ok, view, _html} = live(conn, ~p"/settings/storage-roots")
      release = Repo.get_by!(Cantella.Catalogue.Release, title: "Vulgar")

      view |> form("#plan-move-#{masters.id}-#{release.id}", %{to: lossy.id}) |> render_submit()
      view |> element("#cancel-move") |> render_click()

      refute has_element?(view, "#move-preview")
    end

    test "says nothing when a root holds any audio", %{conn: conn, masters: masters, scope: admin} do
      {:ok, _} = Library.change_holds(admin, masters, %{holds: "any"})

      {:ok, view, _html} = live(conn, ~p"/settings/storage-roots")

      refute has_element?(view, "#misplaced")
    end
  end
end
