defmodule Cantella.Library.RootMovesTest do
  # Writes settings or Storage Roots other tests also write: run alone, or the
  # unique indexes deadlock.
  use Cantella.DataCase, async: false

  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures

  alias Cantella.{Library, Repo, Settings}
  alias Cantella.Library.{AudioFile, FileHistory, RecycleBin, RootMoves}

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    admin = scope_fixture(:admin)
    masters = Path.join(dir, "masters")
    lossy = Path.join(dir, "lossy")
    bin = Path.join(dir, "bin")
    Enum.each([masters, lossy, bin], &File.mkdir_p!/1)
    :ok = Settings.put("recycle_bin_path", bin)

    {:ok, masters_root} = Library.create_storage_root(admin, %{name: "Masters", path: masters})
    {:ok, lossy_root} = Library.create_storage_root(admin, %{name: "Lossy", path: lossy})
    {:ok, masters_root} = Library.change_holds(admin, masters_root, %{holds: "lossless"})
    {:ok, lossy_root} = Library.change_holds(admin, lossy_root, %{holds: "lossy"})

    for {folder, file, tags} <- [
          {"Vulgar", "1.flac", %{"title" => "Mouth for War"}},
          {"Vulgar", "2.mp3", %{"title" => "A New Level"}},
          {"Spawn", "1.mp3", %{"title" => "Spawn"}}
        ] do
      audio_file!(Path.join([masters, folder, file]),
        tags: Map.merge(%{"album" => folder, "album_artist" => "Pantera"}, tags),
        seconds: 0.1
      )
    end

    {:ok, _} = Library.start_scan(admin, masters_root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)

    %{
      admin: admin,
      masters: masters_root,
      lossy: lossy_root,
      bin: bin,
      vulgar: Repo.get_by!(Cantella.Catalogue.Release, title: "Vulgar")
    }
  end

  test "finds the files in a root that don't match what it holds", %{
    admin: admin,
    masters: masters,
    lossy: lossy
  } do
    assert {:ok, [found]} = RootMoves.misplaced(admin)

    assert found.root.id == masters.id
    assert found.wanted == "lossless"
    assert found.files == 2
    assert Enum.map(found.releases, &{&1.title, &1.files}) == [{"Spawn", 1}, {"Vulgar", 1}]
    assert Enum.map(found.destinations, & &1.id) == [lossy.id]
  end

  test "says so when no root holds the other kind", %{admin: admin, lossy: lossy} do
    {:ok, _} = Library.change_holds(admin, lossy, %{holds: "lossless"})

    assert {:ok, found} = RootMoves.misplaced(admin)
    assert Enum.all?(found, &(&1.destinations == []))
  end

  test "a root that holds anything has nothing misplaced", %{admin: admin, masters: masters} do
    {:ok, _} = Library.change_holds(admin, masters, %{holds: "any"})

    assert {:ok, []} = RootMoves.misplaced(admin)
  end

  test "plans each file at the same path in the other root", %{
    admin: admin,
    masters: masters,
    lossy: lossy,
    vulgar: vulgar
  } do
    assert {:ok, plan} = RootMoves.plan(admin, vulgar.id, masters, lossy)

    assert [%{reason: nil, from: from, to: to}] = plan.files
    assert from == Path.join(masters.path, "Vulgar/2.mp3")
    assert to == Path.join(lossy.path, "Vulgar/2.mp3")
    assert plan.skipped == []
  end

  test "won't plan a move to a root that doesn't hold the kind, or to itself", %{
    admin: admin,
    masters: masters,
    lossy: lossy,
    vulgar: vulgar
  } do
    assert {:error, :same_root} = RootMoves.plan(admin, vulgar.id, masters, masters)
    {:ok, lossy} = Library.change_holds(admin, lossy, %{holds: "lossless"})
    assert {:error, :wrong_root} = RootMoves.plan(admin, vulgar.id, masters, lossy)
  end

  test "skips a file when another is already at its place", %{
    admin: admin,
    masters: masters,
    lossy: lossy,
    vulgar: vulgar
  } do
    File.mkdir_p!(Path.join(lossy.path, "Vulgar"))
    File.write!(Path.join(lossy.path, "Vulgar/2.mp3"), "something else")

    assert {:ok, %{files: [], skipped: [%{reason: reason}]}} =
             RootMoves.plan(admin, vulgar.id, masters, lossy)

    assert reason =~ "already at that place"
    assert {:error, :nothing_to_move} = RootMoves.queue(admin, vulgar.id, masters, lossy)
  end

  test "skips a file whose folder in the new root is a link", %{
    admin: admin,
    masters: masters,
    lossy: lossy,
    vulgar: vulgar,
    tmp_dir: dir
  } do
    outside = Path.join(dir, "outside")
    File.mkdir_p!(outside)
    :ok = File.ln_s(outside, Path.join(lossy.path, "Vulgar"))

    assert {:ok, %{files: [], skipped: [%{reason: reason}]}} =
             RootMoves.plan(admin, vulgar.id, masters, lossy)

    assert reason =~ "is a link"
    assert {:error, :nothing_to_move} = RootMoves.queue(admin, vulgar.id, masters, lossy)
    assert File.ls!(outside) == []
  end

  test "skips a file that has become a link, so nothing outside the library is pulled in", %{
    admin: admin,
    masters: masters,
    lossy: lossy,
    vulgar: vulgar,
    tmp_dir: dir
  } do
    secret = Path.join(dir, "secret.txt")
    File.write!(secret, "not music")
    mp3 = Path.join(masters.path, "Vulgar/2.mp3")
    File.rm!(mp3)
    :ok = File.ln_s(secret, mp3)

    assert {:ok, %{files: [], skipped: [%{reason: reason}]}} =
             RootMoves.plan(admin, vulgar.id, masters, lossy)

    assert reason =~ "isn't a plain file"
    assert {:error, :nothing_to_move} = RootMoves.queue(admin, vulgar.id, masters, lossy)
  end

  test "only Editors can plan or move" do
    viewer = scope_fixture(:viewer)
    root = %Cantella.Library.StorageRoot{}

    assert {:error, :unauthorized} = RootMoves.plan(viewer, Ecto.UUID.generate(), root, root)
  end

  test "moves the file, keeping its Audio File and history, and recycles the original", %{
    admin: admin,
    masters: masters,
    lossy: lossy,
    bin: bin,
    vulgar: vulgar
  } do
    file = Repo.get_by!(AudioFile, storage_root_id: masters.id, relative_path: "Vulgar/2.mp3")
    original = File.read!(Path.join(masters.path, "Vulgar/2.mp3"))

    assert {:ok, _job} = RootMoves.queue(admin, vulgar.id, masters, lossy)
    assert %{success: 1, failure: 0} = Oban.drain_queue(queue: :tags)

    moved = Repo.get!(AudioFile, file.id)
    assert moved.storage_root_id == lossy.id
    assert moved.relative_path == "Vulgar/2.mp3"
    assert moved.track_id == file.track_id
    assert File.read!(Path.join(lossy.path, "Vulgar/2.mp3")) == original
    refute File.exists?(Path.join(lossy.path, "Vulgar/2.mp3.part"))

    # The original is in the Recycle Bin, not gone.
    refute File.exists?(Path.join(masters.path, "Vulgar/2.mp3"))
    assert File.read!(Path.join(bin, "Masters/Vulgar/2.mp3")) == original
    assert {:ok, [batch]} = RecycleBin.batches(admin)
    assert batch.title =~ "moved to Lossy"

    assert Enum.any?(
             FileHistory.list_versions(moved),
             &(&1.kind == :moved and &1.details["from_storage_root_id"] == masters.id)
           )

    # The lossless file stayed, and the other Release is still to move.
    assert File.exists?(Path.join(masters.path, "Vulgar/1.flac"))
    assert {:ok, [%{files: 1, releases: [%{title: "Spawn"}]}]} = RootMoves.misplaced(admin)
  end
end
