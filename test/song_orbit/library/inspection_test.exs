defmodule SongOrbit.Library.InspectionTest do
  use SongOrbit.DataCase, async: true
  use Oban.Testing, repo: SongOrbit.Repo

  import SongOrbit.AccountsFixtures
  import SongOrbit.AudioFixtures

  alias SongOrbit.Library
  alias SongOrbit.Library.{AudioFile, InspectWorker}

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    admin = scope_fixture(:admin)
    {:ok, root} = Library.create_storage_root(admin, %{name: "Music", path: dir})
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
    assert_enqueued(worker: InspectWorker, meta: %{label: "Read file details · Music"})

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
end
