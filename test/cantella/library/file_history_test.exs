defmodule Cantella.Library.FileHistoryTest do
  # Writes settings or Storage Roots other tests also write: run alone, or the
  # unique indexes deadlock.
  use Cantella.DataCase, async: false
  use Oban.Testing, repo: Cantella.Repo

  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures

  alias Cantella.{Library, TagSnapshots}
  alias Cantella.Library.{AudioFile, FileHistory, Scan, ScanWorker, StorageRoot}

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

  defp rescan!(admin, root) do
    {:ok, _scan} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
  end

  defp file!(root, rel), do: Repo.get_by!(AudioFile, storage_root_id: root.id, relative_path: rel)
  defp kinds(file), do: file |> FileHistory.list_versions() |> Enum.map(& &1.kind)

  # A later mtime makes the next Scan read the file again.
  defp touch_later!(path), do: File.touch!(path, System.os_time(:second) + 60)

  test "a new file is first seen, with its baseline", %{admin: admin, root: root} do
    audio_file!(Path.join(root.path, "low.flac"))
    rescan!(admin, root)

    file = file!(root, "low.flac")
    assert [%{kind: :first_seen, tag_snapshot_id: id}] = FileHistory.list_versions(file)
    assert id == TagSnapshots.get_baseline(file).id
  end

  test "a moved file keeps its identity and history", %{admin: admin, root: root} do
    path = audio_file!(Path.join(root.path, "Incoming/01 Speed of Life.flac"))
    rescan!(admin, root)
    original = file!(root, "Incoming/01 Speed of Life.flac")

    File.mkdir_p!(Path.join(root.path, "Low"))
    File.rename!(path, Path.join(root.path, "Low/01 Speed of Life.flac"))
    rescan!(admin, root)

    moved = file!(root, "Low/01 Speed of Life.flac")
    assert moved.id == original.id
    refute moved.missing_since
    assert Repo.aggregate(AudioFile, :count) == 1
    assert kinds(moved) == [:moved, :missing, :first_seen]

    assert [%{details: %{"from" => "Incoming/01 Speed of Life.flac"}} | _] =
             FileHistory.list_versions(moved)

    assert TagSnapshots.get_baseline(moved).file_hash == original.file_hash
  end

  test "a copy is a new Audio File, not a move", %{admin: admin, root: root} do
    path = audio_file!(Path.join(root.path, "a.flac"))
    rescan!(admin, root)
    File.cp!(path, Path.join(root.path, "b.flac"))
    rescan!(admin, root)

    refute file!(root, "a.flac").id == file!(root, "b.flac").id
    assert kinds(file!(root, "b.flac")) == [:first_seen]
  end

  test "tags edited outside Cantella get a new Tag Snapshot", %{admin: admin, root: root} do
    path = audio_file!(Path.join(root.path, "low.mp3"), tags: %{title: "Before"})
    original = File.read!(path)
    rescan!(admin, root)

    edit_tags!(path, %{"title" => "After"})
    touch_later!(path)
    rescan!(admin, root)

    file = file!(root, "low.mp3")

    assert [%{kind: :tags_changed, tag_snapshot_id: id}, %{kind: :first_seen}] =
             FileHistory.list_versions(file)

    snapshot = Repo.get!(TagSnapshots.TagSnapshot, id)
    assert snapshot.kind == :tags_changed and snapshot.file_hash == file.file_hash
    refute file.audio_changed_at

    assert :ok = TagSnapshots.restore(TagSnapshots.get_baseline(file), path, path)
    assert File.read!(path) == original
  end

  test "a touched but unchanged file records nothing", %{admin: admin, root: root} do
    path = audio_file!(Path.join(root.path, "low.flac"))
    rescan!(admin, root)
    touch_later!(path)
    rescan!(admin, root)

    assert kinds(file!(root, "low.flac")) == [:first_seen]
  end

  test "different audio at the same path is flagged for review", %{admin: admin, root: root} do
    path = audio_file!(Path.join(root.path, "low.flac"))
    rescan!(admin, root)
    before = file!(root, "low.flac")

    audio_file!(path, args: ~w(-ar 16000))
    touch_later!(path)
    rescan!(admin, root)

    file = file!(root, "low.flac")
    assert file.id == before.id
    refute file.audio_hash == before.audio_hash
    assert file.audio_changed_at
    assert kinds(file) == [:audio_changed, :first_seen]

    assert {:error, :unauthorized} = Library.accept_audio_change(scope_fixture(:viewer), file)
    editor = scope_fixture(:editor)
    assert {:ok, %{audio_changed_at: nil} = file} = Library.accept_audio_change(editor, file)

    assert [%{kind: :audio_reviewed, details: %{"by" => by}} | _] =
             FileHistory.list_versions(file)

    assert by == editor.user.username
  end

  test "records going missing and being found again", %{admin: admin, root: root} do
    path = audio_file!(Path.join(root.path, "low.flac"))
    rescan!(admin, root)
    File.rename!(path, path <> ".bak")
    rescan!(admin, root)
    File.rename!(path <> ".bak", path)
    rescan!(admin, root)

    assert kinds(file!(root, "low.flac")) == [:found, :missing, :first_seen]
  end

  describe "scheduled rescans" do
    defp scan_started!(root, minutes_ago) do
      at = DateTime.add(DateTime.utc_now(:second), -minutes_ago, :minute)

      Repo.insert!(%Scan{
        storage_root_id: root.id,
        status: :completed,
        inserted_at: at,
        updated_at: at
      })
    end

    test "start when the interval has passed", %{admin: admin, root: root} do
      {:ok, root} = Library.change_rescan_interval(admin, root, %{"rescan_interval" => "60"})
      scan_started!(root, 61)

      # Scheduling only queues jobs, so these roots needn't exist on disk.
      recent = Repo.insert!(%StorageRoot{name: "Recent", path: "/recent", rescan_interval: 60})
      scan_started!(recent, 30)
      off = Repo.insert!(%StorageRoot{name: "Off", path: "/off"})
      {:ok, off} = Library.change_rescan_interval(admin, off, %{"rescan_interval" => ""})
      assert off.rescan_interval == nil
      new = Repo.insert!(%StorageRoot{name: "New", path: "/new"})

      assert :ok = Library.start_due_scans()

      assert_enqueued(worker: ScanWorker, args: %{storage_root_id: root.id})
      assert_enqueued(worker: ScanWorker, args: %{storage_root_id: new.id})
      refute_enqueued(worker: ScanWorker, args: %{storage_root_id: recent.id})
      refute_enqueued(worker: ScanWorker, args: %{storage_root_id: off.id})
    end

    test "only accept the offered intervals", %{admin: admin, root: root} do
      assert {:error, %Ecto.Changeset{}} =
               Library.change_rescan_interval(admin, root, %{"rescan_interval" => "7"})

      assert {:error, :unauthorized} =
               Library.change_rescan_interval(scope_fixture(:editor), root, %{
                 "rescan_interval" => "60"
               })
    end
  end
end
