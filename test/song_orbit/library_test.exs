defmodule SongOrbit.LibraryTest do
  use SongOrbit.DataCase, async: true

  import SongOrbit.AccountsFixtures

  alias SongOrbit.Library
  alias SongOrbit.Library.StorageRoot

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    %{admin: scope_fixture(:admin), dir: dir}
  end

  describe "create_storage_root/2" do
    test "stores a normalised absolute path", %{admin: admin, dir: dir} do
      assert {:ok, %StorageRoot{path: path}} =
               Library.create_storage_root(admin, %{name: "Music", path: dir <> "/./"})

      assert path == dir
    end

    test "rejects relative, root, missing and unreadable paths", %{admin: admin, dir: dir} do
      for {path, message} <- [
            {"music", "must be an absolute path"},
            {"/", "can't be the filesystem root"},
            {Path.join(dir, "missing"), "Doesn't exist"}
          ] do
        assert {:error, changeset} = Library.create_storage_root(admin, %{name: "X", path: path})
        assert message in errors_on(changeset).path
      end
    end

    test "allows a read-only directory", %{admin: admin, dir: dir} do
      File.chmod!(dir, 0o555)
      on_exit(fn -> File.chmod(dir, 0o755) end)

      assert {:ok, root} = Library.create_storage_root(admin, %{name: "Archive", path: dir})
      assert %{status: :read_only} = Library.check_storage_root(root)
    end

    test "rejects roots nested inside or around another root", %{admin: admin, dir: dir} do
      inner = Path.join(dir, "flac")
      File.mkdir_p!(inner)
      {:ok, _} = Library.create_storage_root(admin, %{name: "Inner", path: inner})

      assert {:error, changeset} = Library.create_storage_root(admin, %{name: "Outer", path: dir})
      assert ~s(overlaps the Storage Root "Inner") in errors_on(changeset).path

      deeper = Path.join(inner, "a")
      File.mkdir_p!(deeper)
      assert {:error, _} = Library.create_storage_root(admin, %{name: "Deeper", path: deeper})
    end

    test "a sibling whose name shares a prefix is not an overlap", %{admin: admin, dir: dir} do
      for sub <- ["music", "music-lossy"], do: File.mkdir_p!(Path.join(dir, sub))

      assert {:ok, _} =
               Library.create_storage_root(admin, %{name: "A", path: Path.join(dir, "music")})

      assert {:ok, _} =
               Library.create_storage_root(admin, %{
                 name: "B",
                 path: Path.join(dir, "music-lossy")
               })
    end

    test "names and paths are unique", %{admin: admin, dir: dir} do
      {:ok, _} = Library.create_storage_root(admin, %{name: "Music", path: dir})
      assert {:error, changeset} = Library.create_storage_root(admin, %{name: "Music", path: dir})
      assert errors_on(changeset)[:name] || errors_on(changeset)[:path]
    end

    test "only Admins may add roots", %{dir: dir} do
      for role <- [:editor, :viewer] do
        assert {:error, :unauthorized} =
                 Library.create_storage_root(scope_fixture(role), %{name: "M", path: dir})
      end
    end
  end

  describe "rename and remove" do
    setup %{admin: admin, dir: dir} do
      {:ok, root} = Library.create_storage_root(admin, %{name: "Music", path: dir})
      %{root: root}
    end

    test "renaming changes only the name", %{admin: admin, root: root} do
      assert {:ok, renamed} =
               Library.rename_storage_root(admin, root, %{name: "NAS", path: "/elsewhere"})

      assert renamed.name == "NAS"
      assert renamed.path == root.path
    end

    test "removing never touches files on disk", %{admin: admin, root: root, dir: dir} do
      File.write!(Path.join(dir, "01 Track.flac"), "audio")
      assert {:ok, _} = Library.remove_storage_root(admin, root)
      assert File.read!(Path.join(dir, "01 Track.flac")) == "audio"
    end

    test "Editors can't rename or remove", %{root: root} do
      editor = scope_fixture(:editor)
      assert {:error, :unauthorized} = Library.rename_storage_root(editor, root, %{name: "X"})
      assert {:error, :unauthorized} = Library.remove_storage_root(editor, root)
    end
  end

  describe "list_directories/2" do
    test "lists visible subfolders, sorted, without files", %{admin: admin, dir: dir} do
      for d <- ["zeppelin", "Bowie", ".hidden"], do: File.mkdir_p!(Path.join(dir, d))
      File.write!(Path.join(dir, "cover.jpg"), "")

      assert {:ok, ["Bowie", "zeppelin"]} = Library.list_directories(admin, dir)
    end

    test "reports a missing folder", %{admin: admin, dir: dir} do
      assert {:error, :enoent} = Library.list_directories(admin, Path.join(dir, "missing"))
    end

    test "is only for Admins", %{dir: dir} do
      assert {:error, :unauthorized} = Library.list_directories(scope_fixture(:editor), dir)
    end
  end

  describe "report_storage_access/0" do
    import ExUnit.CaptureLog

    test "warns about each Storage Root the app can't write, naming its user", %{dir: dir} do
      File.mkdir_p!(Path.join(dir, "ok"))
      File.mkdir_p!(Path.join(dir, "archive"))
      File.chmod!(Path.join(dir, "archive"), 0o555)
      on_exit(fn -> File.chmod(Path.join(dir, "archive"), 0o755) end)

      Repo.insert!(%StorageRoot{name: "NAS", path: Path.join(dir, "ok")})
      Repo.insert!(%StorageRoot{name: "Archive", path: Path.join(dir, "archive")})

      log =
        capture_log(fn ->
          assert [{%StorageRoot{name: "Archive"}, :read_only}] = Library.report_storage_access()
        end)

      assert log =~ ~s(Storage Root "Archive")
      assert log =~ "Not writable by the app"
      assert log =~ ~r/Running as user \d+, group \d+/
      refute log =~ "NAS"
    end
  end
end
