defmodule SongOrbitWeb.Settings.StorageRootsLiveTest do
  use SongOrbitWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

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

    test "flags a read-only root", %{conn: conn, tmp_dir: dir, scope: scope} do
      {:ok, root} = Library.create_storage_root(scope, %{name: "Archive", path: dir})
      File.chmod!(dir, 0o555)
      on_exit(fn -> File.chmod(dir, 0o755) end)

      {:ok, view, _html} = live(conn, ~p"/settings/storage-roots")
      render_async(view)
      assert has_element?(view, ~s(#status-#{root.id}[data-status="read_only"]))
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
    end
  end

  describe "as an Editor" do
    setup :log_in_editor

    test "can't open the page", %{conn: conn} do
      assert {:error, {:redirect, %{to: "/"}}} = live(conn, ~p"/settings/storage-roots")
    end
  end
end
