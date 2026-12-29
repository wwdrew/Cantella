defmodule Cantella.Tagging.RevertTest do
  use Cantella.DataCase, async: true

  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures

  alias Cantella.{Catalogue, Library, Tagging}
  alias Cantella.Catalogue.{Artist, Release}
  alias Cantella.Library.AudioFile
  alias Cantella.Media.Mutagen
  alias Cantella.Tagging.{Revert, TagChange}

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    admin = scope_fixture(:admin)
    editor = scope_fixture(:editor)

    {:ok, root} =
      Library.create_storage_root(admin, %{
        name: "Music #{System.unique_integer([:positive])}",
        path: dir
      })

    for n <- 1..2 do
      tags = %{artist: "Shining", album: "Blackjazz", date: "2010", title: "T#{n}", track: "#{n}"}
      audio_file!(Path.join(dir, "Blackjazz/0#{n}.flac"), tags: tags, seconds: n / 10)
      audio_file!(Path.join(dir, "phone/Blackjazz/0#{n}.m4a"), tags: tags, seconds: n / 10)
    end

    scan!(admin, root)

    %{
      admin: admin,
      editor: editor,
      root: root,
      release: Repo.one!(Release),
      original: bytes(root)
    }
  end

  defp scan!(admin, root) do
    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)
  end

  defp bytes(root),
    do:
      for(
        f <- Repo.all(AudioFile),
        into: %{},
        do: {f.relative_path, File.read!(Path.join(root.path, f.relative_path))}
      )

  defp edit!(scope, release, release_edits) do
    {:ok, release} = Catalogue.get_release(scope, release.id)
    {:ok, plan} = Tagging.plan(scope, release, %{release: release_edits, tracks: %{}})
    {:ok, change} = Tagging.create_change(scope, release, plan)
    Oban.drain_queue(queue: :tags)
    change
  end

  defp revert!(scope, ref, mode) do
    {:ok, plan} = Revert.plan(scope, ref, mode)
    {:ok, change} = Revert.create(scope, ref, plan)
    Oban.drain_queue(queue: :tags)
    {plan, Repo.reload!(change)}
  end

  defp tags(root, rel) do
    {:ok, %{tags: tags}} = Mutagen.read(Path.join(root.path, rel))
    Map.new(tags, fn {k, v} -> {String.downcase(k), v} end)
  end

  test "undoing a change puts back only its fields, on every Copy", %{
    editor: editor,
    root: root,
    release: release
  } do
    first = edit!(editor, release, %{album_artist: "Shining (NO)"})
    edit!(editor, release, %{genre: ["Jazz Metal"]})

    {plan, undo} = revert!(editor, {:release, release.id}, {:undo, first.id})
    assert length(plan.files) == 4

    assert %TagChange{kind: :undo, summary: "Undo: Blackjazz: album artist", status: :completed} =
             undo

    for rel <- ["Blackjazz/01.flac", "phone/Blackjazz/01.m4a"] do
      tags = tags(root, rel)
      refute Map.has_key?(tags, "albumartist") or Map.has_key?(tags, "aart")
      assert tags["genre"] == ["Jazz Metal"] or tags["©gen"] == ["Jazz Metal"]
    end

    assert %Release{artist: %Artist{name: "Shining"}} =
             Repo.one!(Release) |> Repo.preload(:artist)
  end

  test "a field changed again since is kept, and the preview says so", %{
    editor: editor,
    admin: admin,
    root: root,
    release: release
  } do
    first = edit!(editor, release, %{album_artist: "Shining (NO)"})
    edit!(editor, release, %{album_artist: "Shining"})

    # And one file edited in another tool too.
    path = Path.join(root.path, "Blackjazz/01.flac")
    edit_tags!(path, %{"genre" => "Elsewhere"})
    File.touch!(path, System.os_time(:second) + 60)
    scan!(admin, root)

    {:ok, plan} = Revert.plan(editor, {:release, release.id}, {:undo, first.id})

    # The album artist was edited again since, so the undo leaves it; only
    # the totals that change filled in are taken back out.
    refute Enum.any?(plan.files, &Map.has_key?(&1.fields, :album_artist))
    assert Enum.any?(plan.notices, &(&1 =~ "4 fields were changed again since"))
  end

  test "back to before a change reverses it and everything after", %{
    editor: editor,
    root: root,
    release: release
  } do
    first = edit!(editor, release, %{album_artist: "Shining (NO)"})
    edit!(editor, release, %{genre: ["Jazz Metal"]})

    {_plan, change} = revert!(editor, {:release, release.id}, {:before, first.id})
    assert change.kind == :revert

    tags = tags(root, "Blackjazz/02.flac")
    refute Map.has_key?(tags, "albumartist")
    refute Map.has_key?(tags, "genre")
  end

  test "undo the last change picks the newest", %{editor: editor, root: root, release: release} do
    edit!(editor, release, %{album_artist: "Shining (NO)"})
    edit!(editor, release, %{genre: ["Jazz Metal"]})
    revert!(editor, {:release, release.id}, :last)

    tags = tags(root, "Blackjazz/02.flac")
    assert tags["albumartist"] == ["Shining (NO)"]
    refute Map.has_key?(tags, "genre")
  end

  test "back to how it was found restores every file byte for byte, and can be undone", %{
    editor: editor,
    root: root,
    release: release,
    original: original
  } do
    edit!(editor, release, %{album_artist: "Shining (NO)", genre: ["Jazz Metal"]})
    edited = bytes(root)

    {plan, change} = revert!(editor, {:release, release.id}, :baseline)
    assert change.kind == :restore and length(plan.files) == 4
    assert bytes(root) == original

    # Nothing left to restore.
    {:ok, again} = Revert.plan(editor, {:release, release.id}, :baseline)
    assert again.files == [] and again.unchanged == 4

    revert!(editor, {:release, release.id}, {:undo, change.id})
    assert bytes(root) == edited
  end

  test "undoing a restore is refused for a file written again since, so that edit isn't lost", %{
    editor: editor,
    root: root,
    release: release
  } do
    edit!(editor, release, %{album_artist: "Shining (NO)"})
    {_plan, restore} = revert!(editor, {:release, release.id}, :baseline)

    # Written again after the restore.
    edit!(editor, release, %{genre: ["Avant-garde Metal"]})
    after_edit = bytes(root)

    {plan, _} = revert!(editor, {:release, release.id}, {:undo, restore.id})

    assert plan.files == []
    assert Enum.any?(plan.notices, &(&1 =~ "changed again since"))
    assert bytes(root) == after_edit
  end

  test "an edit discarded before its change runs never reaches the file", %{
    editor: editor,
    root: root,
    release: release
  } do
    {:ok, release} = Catalogue.get_release(editor, release.id)
    {:ok, plan} = Tagging.plan(editor, release, %{release: %{genre: ["Metal"]}, tracks: %{}})
    {:ok, change} = Tagging.create_change(editor, release, plan)

    # An Undo started meanwhile discarded one of the waiting files.
    [dropped | _] =
      Repo.all(from f in Cantella.Tagging.TagChangeFile, where: f.tag_change_id == ^change.id)

    path = Repo.get!(AudioFile, dropped.audio_file_id).relative_path
    before = tags(root, path)

    dropped |> Ecto.Changeset.change(status: :discarded) |> Repo.update!()
    Oban.drain_queue(queue: :tags)

    assert tags(root, path) == before
    assert Repo.reload!(dropped).status == :discarded
  end

  test "edits that never reached their files are simply discarded", %{
    editor: editor,
    root: root,
    release: release,
    original: original
  } do
    dirs = ["", "Blackjazz", "phone", "phone/Blackjazz"]
    for dir <- dirs, do: File.chmod!(Path.join(root.path, dir), 0o555)
    on_exit(fn -> for dir <- dirs, do: File.chmod(Path.join(root.path, dir), 0o755) end)

    change = edit!(editor, release, %{album: "Blackjazz (Remastered)"})
    assert [%Release{title: "Blackjazz (Remastered)"}] = Repo.all(Release)

    {plan, _undo} = revert!(editor, {:release, release.id}, {:undo, change.id})
    assert plan.files == [] and length(plan.discard) == 4
    assert [%Release{title: "Blackjazz"}] = Repo.all(Release)
    assert bytes(root) == original
  end

  test "an Artist's Revert covers all their Releases", %{editor: editor, release: release} do
    change = edit!(editor, release, %{genre: ["Jazz Metal"]})
    artist = Repo.get_by!(Artist, name: "Shining")

    assert {:ok, [%TagChange{id: id}]} = Revert.history(editor, {:artist, artist.id})
    assert id == change.id
    assert {:ok, %{files: [_, _, _, _]}} = Revert.plan(editor, {:artist, artist.id}, :last)
  end

  test "only Editors may revert", %{release: release} do
    assert {:error, :unauthorized} =
             Revert.plan(scope_fixture(:viewer), {:release, release.id}, :baseline)
  end
end
