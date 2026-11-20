defmodule Cantella.Library.WavFormatsTest do
  use Cantella.DataCase, async: true

  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures

  alias Cantella.{Catalogue, Library, Tagging, TagSnapshots}
  alias Cantella.Library.AudioFile
  alias Cantella.Tagging.Profile

  @moduletag :tmp_dir

  test "WAV, AIFF and WavPack are scanned, snapshotted and catalogued", %{tmp_dir: dir} do
    admin = scope_fixture(:admin)

    {:ok, root} =
      Library.create_storage_root(admin, %{
        name: "Music #{System.unique_integer([:positive])}",
        path: dir
      })

    tags = %{artist: "Shining", album: "Blackjazz", title: "Fisheye"}
    audio_file!(Path.join(dir, "Blackjazz/01.wav"), tags: Map.put(tags, :track, "1"))
    audio_file!(Path.join(dir, "Blackjazz/02.aiff"), tags: Map.put(tags, :track, "2"))
    audio_file!(Path.join(dir, "Blackjazz/03.wv"), tags: Map.put(tags, :track, "3"))

    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)

    files = Repo.all(from f in AudioFile, order_by: f.relative_path)
    assert Enum.map(files, & &1.format) == [:wav, :aiff, :wv]

    for file <- files do
      assert file.inspection_error == nil
      assert file.snapshot_error == nil
      assert file.audio_hash
      assert %{container: container} = TagSnapshots.get_baseline(file)
      assert container in [:wav, :aiff, :wv]
      refute Profile.writable_format?(file.format)
    end

    {:ok, %{entries: [release]}} = Catalogue.list_releases(admin)
    assert release.title == "Blackjazz"

    editor = scope_fixture(:editor)
    {:ok, full} = Catalogue.get_release(editor, release.id)
    {:ok, plan} = Tagging.plan(editor, full, %{release: %{"title" => "Renamed"}, tracks: %{}})
    assert plan.files == []
    assert Enum.all?(plan.unwritable, &String.contains?(&1.reason, "isn't supported yet"))
  end

  test "an untagged WAV still gets a Recording and an audio hash", %{tmp_dir: dir} do
    admin = scope_fixture(:admin)

    {:ok, root} =
      Library.create_storage_root(admin, %{
        name: "Rips #{System.unique_integer([:positive])}",
        path: dir
      })

    audio_file!(Path.join(dir, "track01.wav"))

    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)

    file = Repo.one!(AudioFile)
    assert file.format == :wav
    assert file.audio_hash
    assert file.recording_id
    assert is_nil(file.track_id)
  end
end
