defmodule SongOrbit.TaggingTest do
  use SongOrbit.DataCase, async: true

  import SongOrbit.AccountsFixtures
  import SongOrbit.AudioFixtures

  alias SongOrbit.{Catalogue, Library, Tagging, TagSnapshots}
  alias SongOrbit.Catalogue.{Release, Track}
  alias SongOrbit.Library.{AudioFile, FileHistory}
  alias SongOrbit.Media.Mutagen
  alias SongOrbit.Tagging.{TagChange, TagChangeFile}

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    admin = scope_fixture(:admin)
    editor = scope_fixture(:editor)

    {:ok, root} =
      Library.create_storage_root(admin, %{
        name: "Music #{System.unique_integer([:positive])}",
        path: dir
      })

    for {n, title} <- [{1, "The Madness and the Damage Done"}, {2, "Fisheye"}] do
      tags = %{artist: "Shining", album: "Blackjazz", date: "2010", title: title, track: "#{n}"}
      audio_file!(Path.join(dir, "flac/Blackjazz/0#{n}.flac"), tags: tags, seconds: n / 10)
      audio_file!(Path.join(dir, "phone/Blackjazz/0#{n}.m4a"), tags: tags, seconds: n / 10)
    end

    scan!(admin, root)
    %{admin: admin, editor: editor, root: root, release: Repo.one!(Release)}
  end

  defp scan!(admin, root) do
    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)
  end

  defp release!(scope, release) do
    {:ok, release} = Catalogue.get_release(scope, release.id)
    release
  end

  defp edit!(scope, release, edits) do
    edits = Map.merge(%{release: %{}, tracks: %{}}, edits)
    release = release!(scope, release)
    {:ok, plan} = Tagging.plan(scope, release, edits)
    {:ok, change} = Tagging.create_change(scope, release, plan)
    Oban.drain_queue(queue: :tags)
    {plan, Repo.preload(Repo.reload!(change), :files)}
  end

  defp tags_on_disk(root, rel) do
    {:ok, %{tags: tags}} = Mutagen.read(Path.join(root.path, rel))
    Map.new(tags, fn {k, v} -> {String.downcase(k), v} end)
  end

  test "writes a Release edit to every file and Copy, each in its own format", %{
    editor: editor,
    root: root,
    release: release
  } do
    audio_hashes = Repo.all(from f in AudioFile, select: {f.id, f.audio_hash}) |> Map.new()

    {plan, change} =
      edit!(editor, release, %{release: %{album_artist: "Shining", genre: ["Jazz Metal"]}})

    assert length(plan.files) == 4
    assert %TagChange{status: :completed, summary: "Blackjazz: album artist, genre"} = change
    assert Enum.all?(change.files, &(&1.status == :written))

    assert %{"albumartist" => ["Shining"], "genre" => ["Jazz Metal"]} =
             tags_on_disk(root, "flac/Blackjazz/01.flac")

    assert %{"aart" => ["Shining"], "©gen" => ["Jazz Metal"]} =
             tags_on_disk(root, "phone/Blackjazz/01.m4a")

    for file <- Repo.all(AudioFile) do
      assert file.audio_hash == audio_hashes[file.id]

      assert file.file_hash ==
               :crypto.hash(:sha256, File.read!(Path.join(root.path, file.relative_path)))

      assert [:tags_written | _] = file |> FileHistory.list_versions() |> Enum.map(& &1.kind)
    end

    # Same Release, now credited to its album artist.
    assert %Release{id: id, artist: %{name: "Shining"}} =
             Repo.one!(Release) |> Repo.preload(:artist)

    assert id == release.id
  end

  test "a rescan afterwards doesn't see a change from outside SongOrbit", %{
    admin: admin,
    editor: editor,
    root: root,
    release: release
  } do
    edit!(editor, release, %{release: %{album_artist: "Shining"}})
    scan!(admin, root)

    file = Repo.get_by!(AudioFile, relative_path: "flac/Blackjazz/01.flac")
    refute :tags_changed in Enum.map(FileHistory.list_versions(file), & &1.kind)
  end

  test "renaming the album keeps the same Release", %{editor: editor, release: release} do
    edit!(editor, release, %{release: %{album: "Blackjazz (Remastered)"}})
    assert [%Release{id: id, title: "Blackjazz (Remastered)"}] = Repo.all(Release)
    assert id == release.id
  end

  test "renumbering writes track totals to the files it writes", %{
    editor: editor,
    root: root,
    release: release
  } do
    [one, two] = release!(editor, release).tracks
    edit!(editor, release, %{tracks: %{one.id => %{track: 2}, two.id => %{track: 1}}})

    assert %{"tracknumber" => ["2"], "tracktotal" => ["2"]} =
             tags_on_disk(root, "flac/Blackjazz/01.flac")

    assert %{"trkn" => ["1/2"]} = tags_on_disk(root, "phone/Blackjazz/02.m4a")
  end

  test "a total a file already has is never replaced, even for a partial album", %{
    editor: editor,
    admin: admin,
    root: root,
    release: release
  } do
    # The files say "of 27", though only tracks 1 and 2 are held.
    for rel <- ["flac/Blackjazz/01.flac", "flac/Blackjazz/02.flac"] do
      edit_tags!(Path.join(root.path, rel), %{"tracktotal" => "27"})
    end

    scan!(admin, root)
    edit!(editor, release, %{release: %{genre: ["Jazz Metal"]}})

    assert %{"tracktotal" => ["27"]} = tags_on_disk(root, "flac/Blackjazz/01.flac")
  end

  test "a missing total is only filled in when the disc is complete", %{
    editor: editor,
    root: root,
    release: release
  } do
    [_one, two] = release!(editor, release).tracks
    # Tracks 1 and 3: track 2 is missing, so no total can be known.
    edit!(editor, release, %{tracks: %{two.id => %{track: 3}}})

    refute Map.has_key?(tags_on_disk(root, "flac/Blackjazz/01.flac"), "tracktotal")
    assert %{"tracknumber" => ["3"]} = tags_on_disk(root, "flac/Blackjazz/02.flac")
    refute Map.has_key?(tags_on_disk(root, "flac/Blackjazz/02.flac"), "tracktotal")
  end

  test "a file changed on disk since it was read is left alone; the rest are written", %{
    editor: editor,
    root: root,
    release: release
  } do
    release = release!(editor, release)

    {:ok, plan} =
      Tagging.plan(editor, release, %{release: %{album_artist: "Shining"}, tracks: %{}})

    {:ok, change} = Tagging.create_change(editor, release, plan)

    changed = Path.join(root.path, "flac/Blackjazz/02.flac")
    edit_tags!(changed, %{"comment" => "edited elsewhere"})
    before = File.read!(changed)
    Oban.drain_queue(queue: :tags)

    files =
      Repo.all(
        from f in TagChangeFile, where: f.tag_change_id == ^change.id, preload: :audio_file
      )

    failed = Enum.find(files, &(&1.audio_file.relative_path == "flac/Blackjazz/02.flac"))

    assert %{status: :unwritten, error: "Changed on disk since it was last read. Scan it first."} =
             failed

    assert File.read!(changed) == before
    assert Enum.count(files, &(&1.status == :written)) == 3
  end

  test "files in a read-only Storage Root are listed as unwritable and skipped", %{
    editor: editor,
    root: root,
    release: release
  } do
    File.chmod!(root.path, 0o555)
    on_exit(fn -> File.chmod(root.path, 0o755) end)

    release = release!(editor, release)

    {:ok, plan} =
      Tagging.plan(editor, release, %{release: %{album_artist: "Shining"}, tracks: %{}})

    assert plan.files == []
    assert [%{reason: "Its Storage Root is read-only"} | _] = plan.unwritable
    assert length(plan.unwritable) == 4
  end

  test "the editor shows Mixed values, from the best Copy first", %{
    editor: editor,
    admin: admin,
    root: root,
    release: release
  } do
    edit_tags!(Path.join(root.path, "phone/Blackjazz/02.m4a"), %{"title" => "Fisheye (phone)"})
    scan!(admin, root)

    {:ok, %{tracks: tracks}} = Tagging.editor(editor, release.id)
    %{values: %{title: title}} = Enum.find(tracks, &(&1.track.track_number == 2))

    assert title.value == "Fisheye"

    assert [{"Fisheye", [%{format: :flac}]}, {"Fisheye (phone)", [%{format: :m4a}]}] =
             title.variants

    # The catalogue keeps the best Copy's title.
    assert Repo.get_by!(Track, track_number: 2).title == "Fisheye"
  end

  test "tags SongOrbit doesn't edit are shown and kept", %{
    editor: editor,
    root: root,
    release: release
  } do
    edit_tags!(Path.join(root.path, "flac/Blackjazz/01.flac"), %{
      "acoustid_id" => "0d3c5d3e-6c8a-4f2b-9b0e-2f5f0f7f6a11"
    })

    Repo.update_all(AudioFile, set: [inspected_at: nil])
    scan!(scope_fixture(:admin), root)

    {:ok, %{other_tags: other}} = Tagging.editor(editor, release.id)
    assert Enum.any?(other, &(String.downcase(&1.key) == "acoustid_id"))

    edit!(editor, release, %{release: %{album_artist: "Shining"}})

    assert %{"acoustid_id" => ["0d3c5d3e-6c8a-4f2b-9b0e-2f5f0f7f6a11"]} =
             tags_on_disk(root, "flac/Blackjazz/01.flac")
  end

  describe "Unwritten Tag Changes" do
    setup %{root: root} do
      File.chmod!(root.path, 0o555)

      for dir <- ["flac", "phone", "flac/Blackjazz", "phone/Blackjazz"],
          do: File.chmod!(Path.join(root.path, dir), 0o555)

      on_exit(fn ->
        for dir <- ["", "flac", "phone", "flac/Blackjazz", "phone/Blackjazz"],
            do: File.chmod(Path.join(root.path, dir), 0o755)
      end)

      :ok
    end

    defp writable!(root) do
      for dir <- ["", "flac", "phone", "flac/Blackjazz", "phone/Blackjazz"],
          do: File.chmod!(Path.join(root.path, dir), 0o755)
    end

    defp bytes(root),
      do:
        for(
          f <- Repo.all(AudioFile),
          into: %{},
          do: {f.id, File.read!(Path.join(root.path, f.relative_path))}
        )

    test "an edit that can't be written still stands, without splitting the album", %{
      editor: editor,
      admin: admin,
      root: root,
      release: release
    } do
      before = bytes(root)
      {plan, change} = edit!(editor, release, %{release: %{album_artist: "Shining"}})

      assert plan.files == [] and length(plan.unwritable) == 4
      assert Enum.all?(change.files, &(&1.status == :unwritten))
      assert bytes(root) == before

      assert [%Release{id: id, artist: %{name: "Shining"}}] =
               Repo.all(Release) |> Repo.preload(:artist)

      assert id == release.id

      # A rescan doesn't undo it.
      scan!(admin, root)
      assert [%Release{artist: %{name: "Shining"}}] = Repo.all(Release) |> Repo.preload(:artist)

      # The editor sees the edit too, not a Mixed field.
      {:ok, %{values: %{album_artist: %{value: "Shining", variants: [_]}}}} =
        Tagging.editor(editor, release.id)

      assert %{unwritten: %{count: 4}, ready: %{count: 0}} = Tagging.attention()
    end

    test "becoming writable doesn't write anything; an Editor does", %{
      editor: editor,
      admin: admin,
      root: root,
      release: release
    } do
      edit!(editor, release, %{release: %{album_artist: "Shining"}})
      writable!(root)
      before = bytes(root)
      scan!(admin, root)
      Oban.drain_queue(queue: :tags)

      assert bytes(root) == before
      assert %{ready: %{count: 4}, unwritten: %{count: 0}} = Tagging.attention()

      ids = for %{change_file: cf} <- Tagging.unwritten(release_id: release.id), do: cf.id
      assert {:error, :unauthorized} = Tagging.write_unwritten(scope_fixture(:viewer), ids)
      assert {:ok, 4} = Tagging.write_unwritten(editor, ids)
      Oban.drain_queue(queue: :tags)

      assert %{"albumartist" => ["Shining"]} = tags_on_disk(root, "flac/Blackjazz/01.flac")
      assert Tagging.unwritten(release_id: release.id) == []
      assert %{ready: %{count: 0}} = Tagging.attention()
    end

    test "discarding puts the catalogue back to what the files say", %{
      editor: editor,
      release: release
    } do
      edit!(editor, release, %{release: %{album: "Blackjazz (Remastered)"}})
      assert [%Release{title: "Blackjazz (Remastered)"}] = Repo.all(Release)

      ids = for %{change_file: cf} <- Tagging.unwritten(release_id: release.id), do: cf.id
      assert {:ok, 4} = Tagging.discard(editor, ids)

      assert [%Release{title: "Blackjazz"}] = Repo.all(Release)
      assert Tagging.unwritten(release_id: release.id) == []
    end

    test "an edit made elsewhere meanwhile is a conflict, never resolved by itself", %{
      editor: editor,
      admin: admin,
      root: root,
      release: release
    } do
      edit!(editor, release, %{release: %{album_artist: "Shining"}})
      writable!(root)
      path = Path.join(root.path, "flac/Blackjazz/01.flac")
      edit_tags!(path, %{"albumartist" => "Shining (Norway)"})
      # A later mtime, as a real edit has, so the Scan reads it again.
      File.touch!(path, System.os_time(:second) + 60)
      scan!(admin, root)

      [conflict] =
        for %{change_file: %{status: :conflict} = cf} <- Tagging.unwritten(release_id: release.id),
            do: cf

      assert conflict.error =~ "changed outside SongOrbit"
      assert %{conflicts: %{count: 1}} = Tagging.attention()

      assert %{"albumartist" => ["Shining (Norway)"]} =
               tags_on_disk(root, "flac/Blackjazz/01.flac")

      # Keeping the edit writes it.
      {:ok, 1} = Tagging.write_unwritten(editor, [conflict.id])
      Oban.drain_queue(queue: :tags)
      assert %{"albumartist" => ["Shining"]} = tags_on_disk(root, "flac/Blackjazz/01.flac")
    end
  end

  test "only Editors may edit", %{release: release} do
    viewer = scope_fixture(:viewer)
    assert {:error, :unauthorized} = Tagging.editor(viewer, release.id)
  end

  test "the Tag Snapshot from before the write can restore the file", %{
    editor: editor,
    root: root,
    release: release
  } do
    path = Path.join(root.path, "flac/Blackjazz/01.flac")
    original = File.read!(path)
    {_plan, change} = edit!(editor, release, %{release: %{album_artist: "Shining"}})

    file =
      Enum.find(
        change.files,
        &(&1.audio_file_id == Repo.get_by!(AudioFile, relative_path: "flac/Blackjazz/01.flac").id)
      )

    snapshot = Repo.get!(TagSnapshots.TagSnapshot, file.before_snapshot_id)
    assert :ok = TagSnapshots.restore(snapshot, path, path <> ".restored")
    assert File.read!(path <> ".restored") == original
  end
end
