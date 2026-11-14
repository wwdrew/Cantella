defmodule SongOrbit.Library.OverviewTest do
  use SongOrbit.DataCase, async: true

  import SongOrbit.AccountsFixtures
  import SongOrbit.AudioFixtures

  alias SongOrbit.Library
  alias SongOrbit.Library.AudioFile

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    admin = scope_fixture(:admin)
    {:ok, root} = Library.create_storage_root(admin, %{name: "Music", path: dir})

    audio_file!(Path.join(dir, "Low/01 Speed of Life.flac"),
      tags: %{title: "Speed of Life", artist: "David Bowie"}
    )

    audio_file!(Path.join(dir, "Low/02 Breaking Glass.mp3"), cover: true)
    audio_file!(Path.join(dir, "Low/03 Gone.flac"))
    File.write!(Path.join(dir, "broken.flac"), "not audio at all")

    {:ok, _scan} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    File.rm!(Path.join(dir, "Low/03 Gone.flac"))
    {:ok, _scan} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)

    %{admin: admin, viewer: scope_fixture(:viewer)}
  end

  test "counts what's present, and missing files apart", %{viewer: viewer} do
    {:ok, overview} = Library.overview(viewer)

    assert %{audio_files: 3, missing: 1, unreadable: 1, storage_roots: 1} = overview
    assert overview.with_artwork == 1
    assert overview.formats == [flac: 2, mp3: 1]
    assert overview.size > 0
    assert overview.duration_ms > 0
    assert length(overview.recent) == 3
    assert Enum.any?(overview.recent, &(AudioFile.tag(&1, :title) == "Speed of Life"))
  end

  test "filters the Files list", %{viewer: viewer} do
    {:ok, %{entries: [missing]}} = Library.list_audio_files(viewer, filter: :missing)
    assert missing.relative_path == "Low/03 Gone.flac"

    {:ok, %{entries: [unreadable], total: 1}} =
      Library.list_audio_files(viewer, filter: :unreadable)

    assert unreadable.relative_path == "broken.flac"
  end

  test "reads common tags whatever the format" do
    assert AudioFile.tag(%AudioFile{tags: %{"TITLE" => ["Low"]}}, :title) == "Low"
    assert AudioFile.tag(%AudioFile{tags: %{"TPE1" => ["Bowie"]}}, :artist) == "Bowie"
    assert AudioFile.tag(%AudioFile{tags: %{"©nam" => ["Warszawa"]}}, :title) == "Warszawa"
    assert AudioFile.tag(%AudioFile{tags: %{}}, :title) == nil
  end
end
