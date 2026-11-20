defmodule Cantella.Library.InspectionTest do
  use Cantella.DataCase, async: true
  use Oban.Testing, repo: Cantella.Repo

  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures

  alias Cantella.Library
  alias Cantella.Library.{AudioFile, InspectWorker}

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

  defp scan_and_inspect!(admin, root) do
    {:ok, _scan} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
  end

  defp file!(root, rel), do: Repo.get_by!(AudioFile, storage_root_id: root.id, relative_path: rel)

  test "a Scan is followed by reading each file's details", %{admin: admin, root: root} do
    audio_file!(Path.join(root.path, "Low/01 Speed of Life.mp3"),
      tags: %{title: "Speed of Life", artist: "David Bowie"},
      cover: true
    )

    {:ok, _scan} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    assert_enqueued(worker: InspectWorker, meta: %{label: "Reading file details · #{root.name}"})

    assert %{success: 1} = Oban.drain_queue(queue: :inspect)

    file = file!(root, "Low/01 Speed of Life.mp3")
    assert %AudioFile{codec: "mp3", sample_rate: 8000, channels: 1, tag_format: "ID3v2.3"} = file
    assert file.tags["TIT2"] == ["Speed of Life"]
    assert [%{"type" => "Front cover", "mime" => "image/png"}] = file.pictures
    assert file.inspected_at
    refute file.inspection_error
  end

  test "a file that can't be read is recorded, and the job still succeeds",
       %{admin: admin, root: root} do
    File.write!(Path.join(root.path, "broken.flac"), "not audio at all")
    audio_file!(Path.join(root.path, "fine.flac"))

    {:ok, _scan} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    assert %{success: 1, failure: 0} = Oban.drain_queue(queue: :inspect)

    assert %AudioFile{inspection_error: error, inspected_at: %DateTime{}} =
             file!(root, "broken.flac")

    assert error =~ "No readable audio stream"
    assert %AudioFile{inspection_error: nil, codec: "flac"} = file!(root, "fine.flac")
  end

  test "rescans only re-read files that changed", %{admin: admin, root: root} do
    same = audio_file!(Path.join(root.path, "same.flac"))
    changed = audio_file!(Path.join(root.path, "changed.flac"), tags: %{title: "Before"})
    scan_and_inspect!(admin, root)
    first_read = file!(root, "same.flac").inspected_at

    audio_file!(changed, tags: %{title: "After"})
    File.touch!(changed, System.os_time(:second) + 60)
    {:ok, _scan} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)

    assert file!(root, "same.flac").inspected_at == first_read
    assert file!(root, "changed.flac").inspected_at == nil

    Oban.drain_queue(queue: :inspect)
    assert file!(root, "changed.flac").tags["title"] == ["After"]
    assert File.exists?(same)
  end

  describe "baseline Tag Snapshots" do
    alias Cantella.TagSnapshots
    alias Cantella.TagSnapshots.SkeletonStore

    test "are taken on first sight, outside the Storage Root", %{admin: admin, root: root} do
      path =
        audio_file!(Path.join(root.path, "Low/01 Speed of Life.flac"), tags: %{title: "Speed"})

      original = File.read!(path)
      scan_and_inspect!(admin, root)

      file = file!(root, "Low/01 Speed of Life.flac")
      assert file.file_hash == :crypto.hash(:sha256, original)
      assert byte_size(file.audio_hash) == 32
      refute file.snapshot_error

      baseline = TagSnapshots.get_baseline(file)
      assert %{container: :flac, file_hash: hash, audio_hash: audio} = baseline
      assert hash == file.file_hash and audio == file.audio_hash
      assert File.exists?(SkeletonStore.path(baseline.skeleton_hash))
      refute String.starts_with?(SkeletonStore.root(), root.path)
      assert File.ls!(root.path) |> Enum.sort() == ["Low"]
    end

    test "survive later tag edits, and restore the original", %{admin: admin, root: root} do
      path = audio_file!(Path.join(root.path, "low.mp3"), tags: %{title: "Before"})
      original = File.read!(path)
      scan_and_inspect!(admin, root)
      baseline = TagSnapshots.get_baseline(file!(root, "low.mp3"))

      edit_tags!(path, %{"title" => "After"})
      File.touch!(path, System.os_time(:second) + 60)
      scan_and_inspect!(admin, root)

      file = file!(root, "low.mp3")
      assert file.audio_hash == baseline.audio_hash
      refute file.file_hash == baseline.file_hash
      assert TagSnapshots.get_baseline(file) == baseline

      assert :ok = TagSnapshots.restore(baseline, path, path)
      assert File.read!(path) == original
    end

    test "record why a file has none", %{admin: admin, root: root} do
      File.write!(Path.join(root.path, "broken.flac"), "not audio at all")
      scan_and_inspect!(admin, root)

      file = file!(root, "broken.flac")
      assert file.snapshot_error == "Not a FLAC, MP3, MP4, Ogg, WAV, AIFF or WavPack file"
      refute TagSnapshots.get_baseline(file)
    end

    test "are taken for files read before snapshots existed", %{admin: admin, root: root} do
      audio_file!(Path.join(root.path, "old.flac"))
      scan_and_inspect!(admin, root)
      file = file!(root, "old.flac")
      Repo.delete!(TagSnapshots.get_baseline(file))
      Repo.update!(Ecto.Changeset.change(file, audio_hash: nil, file_hash: nil))

      Library.start_inspection(root)
      Oban.drain_queue(queue: :inspect)

      assert file!(root, "old.flac").audio_hash
      assert TagSnapshots.get_baseline(file)
    end
  end

  test "reading details is followed by updating the catalogue", %{admin: admin, root: root} do
    audio_file!(Path.join(root.path, "Low/01 Speed of Life.mp3"),
      tags: %{title: "Speed of Life", artist: "David Bowie", album: "Low", track: "1"}
    )

    scan_and_inspect!(admin, root)

    assert_enqueued(
      worker: Cantella.Catalogue.CatalogueWorker,
      meta: %{label: "Updating the catalogue · #{root.name}"}
    )

    assert %{success: 1} = Oban.drain_queue(queue: :catalogue)

    file = file!(root, "Low/01 Speed of Life.mp3") |> Repo.preload(track: [release: :artist])
    assert file.catalogued_at

    assert %{
             title: "Speed of Life",
             track_number: 1,
             release: %{title: "Low", artist: %{name: "David Bowie"}}
           } = file.track
  end
end
