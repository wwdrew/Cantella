defmodule SongOrbit.Library.CrossRootMovesTest do
  use SongOrbit.DataCase, async: true

  import SongOrbit.AccountsFixtures
  import SongOrbit.AudioFixtures

  alias SongOrbit.Library
  alias SongOrbit.Catalogue.Release
  alias SongOrbit.Library.{AudioFile, FileHistory}
  alias SongOrbit.TagSnapshots.TagSnapshot

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    admin = scope_fixture(:admin)

    roots =
      for name <- ["old", "new"], into: %{} do
        path = Path.join(dir, name)
        File.mkdir_p!(path)
        {:ok, root} = Library.create_storage_root(admin, %{name: name, path: path})
        {String.to_atom(name), root}
      end

    Map.merge(%{admin: admin}, roots)
  end

  defp scan!(admin, root) do
    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)
  end

  # Silence of different lengths, so each track has different audio.
  defp track!(root, rel, title \\ "Fisheye", seconds \\ 0.05) do
    audio_file!(Path.join(root.path, rel),
      tags: %{artist: "Shining", album: "Blackjazz", title: title, track: "1"},
      seconds: seconds
    )
  end

  defp kinds(file),
    do: file |> FileHistory.list_versions() |> Enum.map(& &1.kind) |> Enum.reverse()

  test "a move seen at the new root first is joined when the old root is scanned", %{
    admin: admin,
    old: old,
    new: new
  } do
    path = track!(old, "Blackjazz/02.flac")
    scan!(admin, old)
    original = Repo.one!(AudioFile)

    File.mkdir_p!(Path.join(new.path, "Shining"))
    File.rename!(path, Path.join(new.path, "Shining/02.flac"))
    scan!(admin, new)
    assert Repo.aggregate(AudioFile, :count) == 2

    scan!(admin, old)

    assert [file] = Repo.all(AudioFile)
    assert file.id == original.id
    assert file.storage_root_id == new.id and file.relative_path == "Shining/02.flac"
    refute file.missing_since
    assert kinds(file) == [:first_seen, :missing, :moved]

    assert [%{details: %{"from" => "Blackjazz/02.flac", "from_storage_root_id" => from_root}} | _] =
             FileHistory.list_versions(file)

    assert from_root == old.id
    assert [%Release{title: "Blackjazz"}] = Repo.all(Release)
    assert Repo.reload!(file).track_id
  end

  test "a tag change along the way is recorded, with its own Tag Snapshot", %{
    admin: admin,
    old: old,
    new: new
  } do
    path = track!(old, "02.flac")
    scan!(admin, old)

    moved = Path.join(new.path, "02.flac")
    File.rename!(path, moved)
    edit_tags!(moved, %{"title" => "Fisheye (2024 mix)"})
    scan!(admin, new)
    scan!(admin, old)

    assert [file] = Repo.all(AudioFile)
    assert kinds(file) == [:first_seen, :missing, :moved, :tags_changed]
    assert file.file_hash == :crypto.hash(:sha256, File.read!(moved))

    assert Repo.exists?(
             from s in TagSnapshot,
               where:
                 s.audio_file_id == ^file.id and s.kind == :tags_changed and
                   s.file_hash == ^file.file_hash
           )
  end

  test "adding the new root, then removing the old one, keeps every file's history", %{
    admin: admin,
    old: old,
    new: new
  } do
    for n <- 1..3, do: track!(old, "0#{n}.flac", "Track #{n}", n / 10)
    scan!(admin, old)
    ids = Repo.all(from f in AudioFile, select: f.id, order_by: f.relative_path)

    File.rm_rf!(new.path)
    File.cp_r!(old.path, new.path)
    scan!(admin, new)
    assert Repo.aggregate(AudioFile, :count) == 6

    {:ok, _} = Library.remove_storage_root(admin, old)
    Oban.drain_queue(queue: :catalogue)

    files = Repo.all(from f in AudioFile, order_by: f.relative_path)
    assert Enum.map(files, & &1.id) == ids
    assert Enum.all?(files, &(&1.storage_root_id == new.id and is_nil(&1.missing_since)))
    assert [%Release{}] = Repo.all(Release)
  end

  test "copies are left for a User to decide, then joined by an Editor", %{
    admin: admin,
    old: old,
    new: new
  } do
    path = track!(old, "02.flac")
    scan!(admin, old)
    original = Repo.one!(AudioFile)

    File.cp!(path, Path.join(new.path, "a.flac"))
    File.cp!(path, Path.join(new.path, "b.flac"))
    File.rm!(path)
    scan!(admin, new)
    scan!(admin, old)

    # Two candidates: nothing is joined.
    assert Repo.aggregate(AudioFile, :count) == 3
    assert {:ok, %{possible_moves: 2}} = Library.overview(admin)

    a = Repo.get_by!(AudioFile, relative_path: "a.flac")
    assert [%AudioFile{id: id}] = Library.moved_from_candidates(a)
    assert id == original.id

    assert {:error, :unauthorized} =
             Library.join_move(scope_fixture(:viewer), a, Repo.reload!(original))

    assert {:ok, joined} = Library.join_move(scope_fixture(:editor), a, Repo.reload!(original))
    assert joined.id == original.id and joined.relative_path == "a.flac"
    assert kinds(joined) == [:first_seen, :missing, :moved]

    # The other copy is just a copy now.
    assert {:ok, %{possible_moves: 0}} = Library.overview(admin)
    b = Repo.get_by!(AudioFile, relative_path: "b.flac")
    assert Library.moved_from_candidates(b) == []
    assert {:error, :not_a_possible_move} = Library.join_move(admin, b, joined)
  end

  test "a new file matching several identical missing ones isn't guessed", %{
    admin: admin,
    old: old,
    new: new
  } do
    path = track!(old, "x.flac")
    File.cp!(path, Path.join(old.path, "y.flac"))
    scan!(admin, old)

    File.rename!(path, Path.join(new.path, "z.flac"))
    File.rm!(Path.join(old.path, "y.flac"))
    scan!(admin, old)
    scan!(admin, new)

    z = Repo.get_by!(AudioFile, relative_path: "z.flac")
    assert kinds(z) == [:first_seen]
    assert length(Library.moved_from_candidates(z)) == 2
  end

  test "a copy seen alongside the file that went missing isn't a move", %{
    admin: admin,
    old: old,
    new: new
  } do
    path = track!(old, "02.flac")
    File.cp!(path, Path.join(new.path, "02.flac"))
    scan!(admin, old)
    scan!(admin, new)
    # Seen again after the copy appeared.
    scan!(admin, old)

    File.rm!(path)
    scan!(admin, old)

    assert Repo.aggregate(AudioFile, :count) == 2
    assert {:ok, %{possible_moves: 0}} = Library.overview(admin)
  end

  test "only files first seen in the last 30 days are joined", %{
    admin: admin,
    old: old,
    new: new
  } do
    path = track!(old, "02.flac")
    scan!(admin, old)

    File.cp!(path, Path.join(new.path, "02.flac"))
    scan!(admin, new)

    long_ago = DateTime.add(DateTime.utc_now(:second), -31, :day)

    Repo.update_all(from(f in AudioFile, where: f.storage_root_id == ^new.id),
      set: [first_seen_at: long_ago]
    )

    File.rm!(path)
    scan!(admin, old)

    assert Repo.aggregate(AudioFile, :count) == 2
    assert {:ok, %{possible_moves: 0}} = Library.overview(admin)
  end
end
