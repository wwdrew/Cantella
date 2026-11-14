defmodule SongOrbit.Library.RemoveStorageRootTest do
  use SongOrbit.DataCase, async: true

  import SongOrbit.AccountsFixtures
  import SongOrbit.AudioFixtures

  alias SongOrbit.{Catalogue, Library, TagSnapshots}
  alias SongOrbit.Catalogue.{Recording, Release}
  alias SongOrbit.Library.{AudioFile, AudioFileVersion, Scan, StorageRoot}
  alias SongOrbit.TagSnapshots.{SkeletonStore, TagSnapshot}

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    admin = scope_fixture(:admin)
    music = Path.join(dir, "music")

    for n <- 1..2 do
      audio_file!(Path.join(music, "Blackjazz/0#{n}.flac"),
        tags: %{artist: "Shining", album: "Blackjazz", title: "Track #{n}", track: "#{n}"}
      )
    end

    {:ok, root} = Library.create_storage_root(admin, %{name: "Music", path: music})
    build!(admin, root)
    %{admin: admin, root: root, music: music}
  end

  defp build!(admin, root) do
    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)
  end

  defp versions(file),
    do: file |> Library.FileHistory.list_versions() |> Enum.map(& &1.kind) |> Enum.reverse()

  test "removing keeps history and Tag Snapshots, and leaves the catalogue", %{
    admin: admin,
    root: root
  } do
    files = Repo.all(AudioFile)
    recordings = Enum.map(files, & &1.recording_id)

    assert {:ok, %StorageRoot{detached_at: %DateTime{}}} =
             Library.remove_storage_root(admin, root)

    for file <- Repo.all(AudioFile) do
      assert file.missing_since
      assert file.track_id == nil
      assert TagSnapshots.get_baseline(file)
      assert [:first_seen, :missing] = versions(file)
    end

    assert %AudioFileVersion{details: %{"reason" => "storage_root_removed"}} =
             Repo.get_by!(AudioFileVersion, kind: :missing, audio_file_id: hd(files).id)

    # Out of the catalogue, but the Recordings stay as the files' identity.
    assert Repo.aggregate(Release, :count) == 0
    assert Enum.sort(Enum.map(Repo.all(Recording), & &1.id)) == Enum.sort(recordings)

    # Nothing needs attention, and the root is out of the list.
    assert {:ok, %{missing: 0, storage_roots: 0}} = Library.overview(admin)
    assert {:ok, []} = Library.list_storage_roots(admin)
    assert {:ok, [%{files: 2}]} = Library.list_removed_storage_roots(admin)

    # Removing again is fine; scanning isn't.
    assert {:ok, _} = Library.remove_storage_root(admin, root)
    assert {:error, :removed} = Library.start_scan(admin, root)
  end

  test "a Scan queued before removal doesn't bring the files back", %{admin: admin, root: root} do
    {:ok, scan} = Library.start_scan(admin, root)
    {:ok, _} = Library.remove_storage_root(admin, root)
    Oban.drain_queue(queue: :scans)

    assert %Scan{status: :failed, error: "The Storage Root was removed"} = Repo.reload!(scan)
    assert Repo.aggregate(from(f in AudioFile, where: is_nil(f.missing_since)), :count) == 0
  end

  test "adding the folder again re-attaches it with its history", %{
    admin: admin,
    root: root,
    music: music
  } do
    ids = Repo.all(from f in AudioFile, select: f.id, order_by: f.id)
    recordings = Repo.all(from f in AudioFile, select: f.recording_id, order_by: f.id)
    {:ok, _} = Library.remove_storage_root(admin, root)

    # Its name is free meanwhile.
    other = Path.join(Path.dirname(music), "other")
    File.mkdir_p!(other)
    assert {:ok, _} = Library.create_storage_root(admin, %{name: "Music", path: other})

    assert {:ok, %StorageRoot{id: same, detached_at: nil}} =
             Library.create_storage_root(admin, %{name: "Music (NAS)", path: music})

    assert same == root.id
    build!(admin, Repo.reload!(root))

    assert Repo.all(from f in AudioFile, select: f.id, order_by: f.id) == ids
    assert Repo.all(from f in AudioFile, select: f.recording_id, order_by: f.id) == recordings
    assert [:first_seen, :missing, :found] = versions(Repo.get!(AudioFile, hd(ids)))
    assert [%Release{title: "Blackjazz"}] = Repo.all(Release)
  end

  test "the library under a new path is matched back to its history", %{
    admin: admin,
    root: root,
    music: music
  } do
    ids = Repo.all(from f in AudioFile, select: f.id, order_by: f.relative_path)
    {:ok, _} = Library.remove_storage_root(admin, root)

    moved = Path.join(Path.dirname(music), "nas")
    File.cp_r!(music, moved)
    {:ok, new_root} = Library.create_storage_root(admin, %{name: "NAS", path: moved})
    build!(admin, new_root)

    files = Repo.all(from f in AudioFile, order_by: f.relative_path)
    assert Enum.map(files, & &1.id) == ids
    assert Enum.all?(files, &(&1.storage_root_id == new_root.id and is_nil(&1.missing_since)))
    assert [:first_seen, :missing, :moved] = versions(hd(files))
    assert [%Release{title: "Blackjazz"}] = Repo.all(Release)
    assert {:ok, [%{files: 0}]} = Library.list_removed_storage_roots(admin)
  end

  test "forgetting deletes history and unused snapshot data, only when confirmed", %{
    admin: admin,
    root: root,
    music: music
  } do
    # The same file in another root shares its skeleton, which must survive.
    shared = Path.join(Path.dirname(music), "copy")
    File.mkdir_p!(shared)
    File.cp!(Path.join(music, "Blackjazz/01.flac"), Path.join(shared, "01.flac"))
    {:ok, copy_root} = Library.create_storage_root(admin, %{name: "Copy", path: shared})
    build!(admin, copy_root)

    skeleton = fn rel ->
      Repo.one!(
        from s in TagSnapshot,
          join: f in AudioFile,
          on: s.audio_file_id == f.id,
          where: f.storage_root_id == ^root.id and f.relative_path == ^rel,
          select: s.skeleton_hash
      )
    end

    shared_skeleton = skeleton.("Blackjazz/01.flac")
    own_skeleton = skeleton.("Blackjazz/02.flac")

    assert {:error, :not_removed} = Library.forget_storage_root(admin, root, "Music")
    {:ok, _} = Library.remove_storage_root(admin, root)
    assert {:error, :name_mismatch} = Library.forget_storage_root(admin, root, "music")

    assert {:ok, _} = Library.forget_storage_root(admin, root, "Music")
    refute Repo.reload(root)
    assert Repo.aggregate(from(f in AudioFile, where: f.storage_root_id == ^root.id), :count) == 0
    assert File.exists?(SkeletonStore.path(shared_skeleton))
    refute File.exists?(SkeletonStore.path(own_skeleton))

    # Forgetting twice is fine; Editors can't.
    assert {:ok, _} = Library.forget_storage_root(admin, root, "Music")

    assert {:error, :unauthorized} =
             Library.forget_storage_root(scope_fixture(:editor), copy_root, "Copy")

    assert Catalogue.stats(admin) |> elem(1) |> Map.get(:releases) == 1
  end
end
