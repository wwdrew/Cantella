defmodule SongOrbit.RenamingTest do
  use SongOrbit.DataCase, async: true

  import SongOrbit.AccountsFixtures
  import SongOrbit.AudioFixtures

  alias SongOrbit.{Catalogue, Library, Renaming}
  alias SongOrbit.Catalogue.Release
  alias SongOrbit.Library.AudioFile

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    admin = scope_fixture(:admin)

    {:ok, root} =
      Library.create_storage_root(admin, %{
        name: "Music #{System.unique_integer([:positive])}",
        path: dir
      })

    %{admin: admin, root: root, editor: scope_fixture(:editor)}
  end

  defp blackjazz!(root, folder \\ "rips/blackjazz") do
    for {title, n, seconds} <- [
          {"The Madness and the Damage Done", "1", 0.1},
          {"Fisheye", "2", 0.2}
        ] do
      audio_file!(Path.join([root.path, folder, "track#{n}.flac"]),
        tags: %{
          artist: "Shining",
          album_artist: "Shining",
          album: "Blackjazz",
          date: "2010",
          title: title,
          track: n
        },
        seconds: seconds
      )
    end
  end

  defp catalogue!(admin, root) do
    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)
  end

  defp release!(scope, title) do
    {:ok, release} = Catalogue.get_release(scope, Repo.get_by!(Release, title: title).id)
    release
  end

  defp rename!(scope, release, opts \\ []) do
    {:ok, plan} = Renaming.plan(scope, release, opts)
    {:ok, rename} = Renaming.create(scope, release, plan)
    Oban.drain_queue(queue: :tags, with_safety: false)
    {plan, Renaming.get!(rename.id)}
  end

  defp paths(root),
    do:
      Repo.all(
        from f in AudioFile,
          where: f.storage_root_id == ^root.id,
          select: f.relative_path,
          order_by: 1
      )

  defp on_disk(root) do
    Path.wildcard(Path.join(root.path, "**/*"), match_dot: true)
    |> Enum.reject(&File.dir?/1)
    |> Enum.map(&Path.relative_to(&1, root.path))
    |> Enum.sort()
  end

  test "renames a Release's files to their pattern, and other files follow", %{
    admin: admin,
    editor: editor,
    root: root
  } do
    blackjazz!(root)
    File.write!(Path.join(root.path, "rips/blackjazz/cover.jpg"), "jpeg")
    File.mkdir_p!(Path.join(root.path, "rips/blackjazz/Scans"))
    File.write!(Path.join(root.path, "rips/blackjazz/Scans/back.jpg"), "jpeg")
    File.write!(Path.join(root.path, "rips/.DS_Store"), "")
    catalogue!(admin, root)
    release = release!(editor, "Blackjazz")
    assert Renaming.mismatched(release) == 2
    ids = Repo.all(from f in AudioFile, select: f.id, order_by: f.relative_path)

    {plan, rename} = rename!(editor, release)

    assert Enum.map(plan.files, & &1.to) == [
             "Shining/Blackjazz/01 The Madness and the Damage Done.flac",
             "Shining/Blackjazz/02 Fisheye.flac"
           ]

    assert Enum.map(plan.others, & &1.to) == [
             "Shining/Blackjazz/Scans",
             "Shining/Blackjazz/cover.jpg"
           ]

    assert rename.status == :completed
    assert rename.summary == "Blackjazz: 2 files"

    assert on_disk(root) == [
             "Shining/Blackjazz/01 The Madness and the Damage Done.flac",
             "Shining/Blackjazz/02 Fisheye.flac",
             "Shining/Blackjazz/Scans/back.jpg",
             "Shining/Blackjazz/cover.jpg"
           ]

    # The emptied folders went, .DS_Store and all.
    refute File.exists?(Path.join(root.path, "rips"))
    assert rename.details["removed_folders"] == ["rips/blackjazz", "rips"]

    # Same Audio Files, with a history entry; a rescan sees nothing new or missing.
    file = Repo.get_by!(AudioFile, relative_path: "Shining/Blackjazz/02 Fisheye.flac")
    assert file.id in ids

    assert [%{kind: :renamed, details: %{"from" => "rips/blackjazz/track2.flac"}} | _] =
             Library.FileHistory.list_versions(file)

    catalogue!(admin, root)
    assert Repo.aggregate(from(f in AudioFile, where: not is_nil(f.missing_since)), :count) == 0
    assert Enum.sort(Repo.all(from f in AudioFile, select: f.id)) == Enum.sort(ids)
    assert Renaming.mismatched(release!(editor, "Blackjazz")) == 0
  end

  test "never overwrites: a taken name, or two files given the same one, are skipped", %{
    admin: admin,
    editor: editor,
    root: root
  } do
    blackjazz!(root)
    File.mkdir_p!(Path.join(root.path, "Shining/Blackjazz"))
    File.write!(Path.join(root.path, "Shining/Blackjazz/02 Fisheye.flac"), "someone else's")
    catalogue!(admin, root)
    release = release!(editor, "Blackjazz")

    {:ok, plan} = Renaming.plan(editor, release)

    assert [%{from: "rips/blackjazz/track2.flac", reason: "Something's already at " <> _}] =
             plan.skipped

    assert [%{from: "rips/blackjazz/track1.flac"}] = plan.files

    {:ok, plan} = Renaming.plan(editor, release, pattern: "%album%")

    assert Enum.map(plan.skipped, & &1.reason) ==
             List.duplicate("Another file would also be named Blackjazz.flac", 2)

    assert plan.files == []
  end

  test "other files stay when the folder's audio splits up", %{
    admin: admin,
    editor: editor,
    root: root
  } do
    blackjazz!(root)
    File.write!(Path.join(root.path, "rips/blackjazz/cover.jpg"), "jpeg")
    catalogue!(admin, root)

    {plan, _rename} =
      rename!(editor, release!(editor, "Blackjazz"), pattern: "%title%/%tracknumber%")

    assert plan.others == []

    assert ["1 other file stays in rips/blackjazz/: its audio isn't all going to one new folder"] =
             plan.notices

    assert "rips/blackjazz/cover.jpg" in on_disk(root)
  end

  test "undo puts files back where they were, skipping any moved since", %{
    admin: admin,
    editor: editor,
    root: root
  } do
    blackjazz!(root)
    File.write!(Path.join(root.path, "rips/blackjazz/cover.jpg"), "jpeg")
    catalogue!(admin, root)
    before = on_disk(root)
    {_plan, rename} = rename!(editor, release!(editor, "Blackjazz"))

    # One file is renamed again elsewhere before the undo.
    moved = Repo.get_by!(AudioFile, relative_path: "Shining/Blackjazz/02 Fisheye.flac")
    elsewhere = Repo.update!(Ecto.Changeset.change(moved, relative_path: "elsewhere.flac"))

    {:ok, undo} = Renaming.undo_plan(editor, rename)
    assert [%{reason: "Moved or renamed since"}] = undo.skipped
    Repo.update!(Ecto.Changeset.change(elsewhere, relative_path: moved.relative_path))

    {:ok, undo} = Renaming.undo_plan(editor, rename)
    {:ok, undone} = Renaming.undo(editor, rename, undo)
    Oban.drain_queue(queue: :tags, with_safety: false)

    assert on_disk(root) == before
    refute File.exists?(Path.join(root.path, "Shining"))
    assert %{kind: :undo, status: :completed, undo_of_id: id} = Renaming.get!(undone.id)
    assert id == rename.id
    assert paths(root) == ["rips/blackjazz/track1.flac", "rips/blackjazz/track2.flac"]
  end

  test "missing files and read-only roots stay, and an empty name is an error", %{
    admin: admin,
    editor: editor,
    root: root
  } do
    blackjazz!(root)
    catalogue!(admin, root)
    File.rm!(Path.join(root.path, "rips/blackjazz/track1.flac"))
    catalogue!(admin, root)
    release = release!(editor, "Blackjazz")

    {:ok, plan} = Renaming.plan(editor, release)
    assert [%{reason: "Missing"}] = plan.skipped

    {:ok, plan} = Renaming.plan(editor, release, pattern: "$if(,x)")

    assert Enum.all?(
             plan.skipped,
             &(&1.reason in ["Missing", "The pattern gives this file an empty name"])
           )

    assert {:error, "$foo isn't supported"} = Renaming.plan(editor, release, pattern: "$foo(x)")
    assert {:error, :unauthorized} = Renaming.plan(scope_fixture(:viewer), release)
  end

  test "an interrupted Rename records what moved, needs attention, and can be finished", %{
    admin: admin,
    editor: editor,
    root: root
  } do
    blackjazz!(root)
    catalogue!(admin, root)
    release = release!(editor, "Blackjazz")
    {:ok, plan} = Renaming.plan(editor, release)
    {:ok, rename} = Renaming.create(editor, release, plan)

    # SongOrbit stopped after moving the first file on disk, before recording it.
    [first, _second] = plan.files
    File.mkdir_p!(Path.join(root.path, "Shining/Blackjazz"))
    File.rename!(Path.join(root.path, first.from), Path.join(root.path, first.to))
    Repo.update!(Ecto.Changeset.change(rename, status: :running))
    assert Renaming.renaming?(root.id)

    Renaming.recover_interrupted(DateTime.add(DateTime.utc_now(), 60))

    rename = Renaming.get!(rename.id)
    assert rename.status == :interrupted
    assert %{count: 1} = Renaming.attention()
    assert Enum.frequencies_by(rename.files, & &1.status) == %{renamed: 1, pending: 1}
    assert Repo.get!(AudioFile, first.file.id).relative_path == first.to

    {:ok, _} = Renaming.finish(editor, rename)
    Oban.drain_queue(queue: :tags, with_safety: false)

    assert Renaming.get!(rename.id).status == :completed
    assert %{count: 0} = Renaming.attention()

    assert paths(root) == [
             "Shining/Blackjazz/01 The Madness and the Damage Done.flac",
             "Shining/Blackjazz/02 Fisheye.flac"
           ]
  end

  test "a Scan waits while its Storage Root's files are being renamed", %{
    admin: admin,
    editor: editor,
    root: root
  } do
    blackjazz!(root)
    catalogue!(admin, root)
    release = release!(editor, "Blackjazz")
    {:ok, plan} = Renaming.plan(editor, release)
    {:ok, rename} = Renaming.create(editor, release, plan)
    Repo.update!(Ecto.Changeset.change(rename, status: :running))

    {:ok, scan} = Library.start_scan(admin, root)

    assert {:snooze, _} =
             SongOrbit.Library.ScanWorker.perform(%Oban.Job{args: %{"scan_id" => scan.id}})
  end
end
