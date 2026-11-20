defmodule Cantella.Library.WavFormatsTest do
  use Cantella.DataCase, async: true

  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures

  alias Cantella.{Catalogue, Library, Tagging, TagSnapshots}
  alias Cantella.Catalogue.TagFields
  alias Cantella.Library.AudioFile
  alias Cantella.Media.Mutagen
  alias Cantella.Tagging.Profile

  @moduletag :tmp_dir

  test "WAV, AIFF and WavPack are scanned, snapshotted and catalogued", %{tmp_dir: dir} do
    admin = scope_fixture(:admin)

    {:ok, root} =
      Library.create_storage_root(admin, %{
        name: "Music #{System.unique_integer([:positive])}",
        path: dir
      })

    # ffmpeg leaves WAV/AIFF without mutagen-readable tags; write ID3/APE so
    # Scan catalogues them the same way as FLAC.
    for {name, format, n} <- [{"01.wav", :wav, 1}, {"02.aiff", :aiff, 2}, {"03.wv", :wv, 3}] do
      path = audio_file!(Path.join(dir, "Blackjazz/#{name}"))
      tag_format = Profile.tag_format(format)

      %{set: set, delete: delete} =
        Profile.instructions(tag_format, %{
          artist: "Shining",
          album: "Blackjazz",
          title: "Fisheye",
          track: {n, 3}
        })

      :ok = Mutagen.write(path, tag_format, set, delete)
    end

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
      assert Profile.writable_format?(file.format)
    end

    {:ok, %{entries: [release]}} = Catalogue.list_releases(admin)
    assert release.title == "Blackjazz"

    editor = scope_fixture(:editor)
    {:ok, full} = Catalogue.get_release(editor, release.id)
    audio_hashes = Map.new(files, &{&1.id, &1.audio_hash})

    {:ok, plan} =
      Tagging.plan(editor, full, %{release: %{album_artist: "Shining"}, tracks: %{}})

    assert length(plan.files) == 3
    assert plan.unwritable == []
    {:ok, change} = Tagging.create_change(editor, full, plan)
    Oban.drain_queue(queue: :tags)
    change = Repo.preload(Repo.reload!(change), :files)
    assert change.status == :completed
    assert Enum.all?(change.files, &(&1.status == :written))

    for file <- Repo.all(from f in AudioFile, order_by: f.relative_path) do
      assert file.audio_hash == audio_hashes[file.id]
      assert TagFields.extract(file.tags).album_artist == "Shining"
    end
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
