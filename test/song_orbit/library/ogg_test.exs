defmodule SongOrbit.Library.OggTest do
  use SongOrbit.DataCase, async: true

  import SongOrbit.AccountsFixtures
  import SongOrbit.AudioFixtures

  alias SongOrbit.{Catalogue, Library, TagSnapshots}
  alias SongOrbit.Library.AudioFile

  @moduletag :tmp_dir

  test "Ogg Vorbis and Opus are scanned, snapshotted and catalogued", %{tmp_dir: dir} do
    admin = scope_fixture(:admin)

    {:ok, root} =
      Library.create_storage_root(admin, %{
        name: "Music #{System.unique_integer([:positive])}",
        path: dir
      })

    tags = %{artist: "Shining", album: "Blackjazz", title: "Fisheye"}
    audio_file!(Path.join(dir, "Blackjazz/01.ogg"), tags: Map.put(tags, :track, "1"))
    audio_file!(Path.join(dir, "Blackjazz/02.opus"), tags: Map.put(tags, :track, "2"))

    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)

    files = Repo.all(from f in AudioFile, order_by: f.relative_path)
    assert Enum.map(files, & &1.format) == [:ogg, :opus]

    for file <- files do
      assert file.inspection_error == nil
      assert file.snapshot_error == nil
      assert file.audio_hash
      assert %{container: :ogg} = TagSnapshots.get_baseline(file)
    end

    {:ok, %{entries: [release]}} = Catalogue.list_releases(admin)
    assert release.title == "Blackjazz"
    assert Enum.map(release.file_types, & &1.format) == [:ogg, :opus]
  end
end
