defmodule Cantella.Library.ScanTest do
  use Cantella.DataCase, async: true
  use Oban.Testing, repo: Cantella.Repo

  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures

  alias Cantella.Library
  alias Cantella.Library.{AudioFile, Scan, ScanWorker}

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

  defp scan!(admin, root) do
    {:ok, scan} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Repo.reload!(scan)
  end

  defp files(root) do
    Repo.all(from f in AudioFile, where: f.storage_root_id == ^root.id, order_by: f.relative_path)
  end

  test "queues one Scan per Storage Root at a time", %{admin: admin, root: root} do
    assert {:ok, %Scan{status: :queued} = scan} = Library.start_scan(admin, root)
    assert_enqueued(worker: ScanWorker, args: %{scan_id: scan.id})

    assert {:error, :already_scanning} = Library.start_scan(admin, root)
    assert Repo.aggregate(Scan, :count) == 1
  end

  test "Editors can't start a Scan", %{root: root} do
    assert {:error, :unauthorized} = Library.start_scan(scope_fixture(:editor), root)
  end

  test "creates Audio Files, and a rescan keeps their ids", %{admin: admin, root: root} do
    audio_file!(Path.join(root.path, "Low/01 Speed of Life.flac"))
    audio_file!(Path.join(root.path, "Low/02 Breaking Glass.mp3"))

    assert %Scan{status: :completed, files_seen: 2, files_added: 2} = scan!(admin, root)
    first = files(root)

    assert %Scan{status: :completed, files_seen: 2, files_added: 0} = scan!(admin, root)
    assert Enum.map(files(root), & &1.id) == Enum.map(first, & &1.id)
  end

  test "marks deleted files missing, and clears it when they return", %{admin: admin, root: root} do
    path = audio_file!(Path.join(root.path, "a.flac"))
    scan!(admin, root)

    File.rename!(path, path <> ".bak")
    assert %Scan{files_missing: 1} = scan!(admin, root)
    assert [%AudioFile{missing_since: %DateTime{}}] = files(root)

    File.rename!(path <> ".bak", path)
    scan!(admin, root)
    assert [%AudioFile{missing_since: nil}] = files(root)
  end

  test "an empty folder on a different drive fails the scan and marks nothing missing",
       %{admin: admin, root: root} do
    path = audio_file!(Path.join(root.path, "a.flac"))
    assert %Scan{status: :completed} = scan!(admin, root)
    assert Repo.reload!(root).device_id

    # The share drops out: an empty folder on another drive is left behind.
    File.rm!(path)

    Repo.update_all(from(r in Library.StorageRoot, where: r.id == ^root.id),
      set: [device_id: "0:0"]
    )

    assert %Scan{status: :failed, error: error} = scan!(admin, root)
    assert error =~ "different drive"
    assert [%AudioFile{missing_since: nil}] = files(root)
    assert Repo.reload!(root).device_id == "0:0"
  end

  test "files found on a different drive are accepted, and the drive is remembered",
       %{admin: admin, root: root} do
    audio_file!(Path.join(root.path, "a.flac"))
    scan!(admin, root)
    real = Repo.reload!(root).device_id

    Repo.update_all(from(r in Library.StorageRoot, where: r.id == ^root.id),
      set: [device_id: "0:0"]
    )

    assert %Scan{status: :completed} = scan!(admin, root)
    assert Repo.reload!(root).device_id == real
  end

  test "emptying a folder on the same drive still marks files missing", %{
    admin: admin,
    root: root
  } do
    path = audio_file!(Path.join(root.path, "a.flac"))
    scan!(admin, root)
    File.rm!(path)

    assert %Scan{status: :completed, files_missing: 1} = scan!(admin, root)
  end

  test "a file that has become unreadable is a problem, not a missing file", %{
    admin: admin,
    root: root
  } do
    path = audio_file!(Path.join(root.path, "a.flac"))
    scan!(admin, root)

    File.chmod!(path, 0o000)
    on_exit(fn -> File.chmod(path, 0o644) end)

    assert %Scan{problems_found: 1, files_missing: 0} = scan!(admin, root)
    assert [%AudioFile{missing_since: nil}] = files(root)
  end

  test "an unreadable folder records a problem and marks nothing missing",
       %{admin: admin, root: root} do
    locked = Path.join(root.path, "Locked")
    audio_file!(Path.join(locked, "a.flac"))
    scan!(admin, root)

    File.chmod!(locked, 0o000)
    on_exit(fn -> File.chmod(locked, 0o755) end)

    assert %Scan{status: :completed, problems_found: 1, files_missing: 0} =
             scan = scan!(admin, root)

    assert {:ok, [%{path: "Locked"}]} = Library.list_scan_problems(admin, scan)
    assert [%AudioFile{missing_since: nil}] = files(root)
  end

  test "fails cleanly when the Storage Root is gone", %{admin: admin, root: root} do
    File.rm_rf!(root.path)
    assert %Scan{status: :failed, error: "Doesn't exist"} = scan!(admin, root)
  end

  test "lists Audio Files a page at a time", %{admin: admin, root: root} do
    for n <- 1..3, do: audio_file!(Path.join(root.path, "#{n}.mp3"))
    scan!(admin, root)

    assert {:ok, %{entries: [%{relative_path: "3.mp3"}], page: 2, total_pages: 2, total: 3}} =
             Library.list_audio_files(scope_fixture(:viewer), page: 2, per_page: 2)
  end
end
