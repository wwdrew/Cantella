defmodule SongOrbit.Tagging.OutsideEditTest do
  use SongOrbit.DataCase, async: true

  import SongOrbit.AccountsFixtures
  import SongOrbit.AudioFixtures

  alias SongOrbit.{Library, Tagging}
  alias SongOrbit.Catalogue.Release
  alias SongOrbit.Library.{AudioFile, FileHistory}
  alias SongOrbit.Media.Mutagen
  alias SongOrbit.Tagging.{Revert, TagChange}

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    admin = scope_fixture(:admin)

    {:ok, root} =
      Library.create_storage_root(admin, %{
        name: "Music #{System.unique_integer([:positive])}",
        path: dir
      })

    for n <- 1..2 do
      tags = %{
        artist: "Shining",
        album: "Blackjazz",
        genre: "loud",
        title: "T#{n}",
        track: "#{n}"
      }

      audio_file!(Path.join(dir, "Blackjazz/0#{n}.flac"), tags: tags, seconds: n / 10)
    end

    scan!(admin, root)
    %{admin: admin, root: root, release: Repo.one!(Release)}
  end

  defp scan!(admin, root) do
    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)
  end

  # As another tool would, with a later mtime so the Scan reads it again.
  defp edit_elsewhere!(root, rel, tags) do
    path = Path.join(root.path, rel)
    edit_tags!(path, tags)
    File.touch!(path, System.os_time(:second) + 60)
  end

  test "an edit made in another tool becomes a Tag Change with a field diff", %{
    admin: admin,
    root: root,
    release: release
  } do
    edit_elsewhere!(root, "Blackjazz/01.flac", %{"genre" => "Jazz Metal"})
    scan!(admin, root)

    assert [%TagChange{kind: :outside_edit, release_id: id, summary: summary} = change] =
             Repo.all(TagChange) |> Repo.preload(:files)

    assert id == release.id
    assert summary == "Blackjazz: changed outside SongOrbit (genre)"

    assert [%{status: :written, fields: %{"genre" => %{"old" => "loud", "new" => "Jazz Metal"}}}] =
             change.files

    file = Repo.get_by!(AudioFile, relative_path: "Blackjazz/01.flac")
    change_id = change.id

    assert [%{kind: :tags_changed, details: %{"tag_change_id" => ^change_id}} | _] =
             FileHistory.list_versions(file)
  end

  test "edits to one Release a few minutes apart are one Tag Change", %{admin: admin, root: root} do
    edit_elsewhere!(root, "Blackjazz/01.flac", %{"genre" => "Jazz Metal"})
    scan!(admin, root)
    edit_elsewhere!(root, "Blackjazz/02.flac", %{"title" => "Fisheye"})
    scan!(admin, root)

    assert [%TagChange{summary: summary} = change] = Repo.all(TagChange) |> Repo.preload(:files)
    assert summary == "Blackjazz: changed outside SongOrbit (genre, track title)"
    assert length(change.files) == 2
  end

  test "an outside edit can be undone", %{admin: admin, root: root} do
    edit_elsewhere!(root, "Blackjazz/01.flac", %{"genre" => "Jazz Metal"})
    scan!(admin, root)
    change = Repo.one!(TagChange)
    editor = scope_fixture(:editor)

    {:ok, plan} = Revert.plan(editor, {:change, change.id}, {:undo, change.id})
    {:ok, _undo} = Revert.create(editor, {:change, change.id}, plan)
    Oban.drain_queue(queue: :tags)

    {:ok, %{tags: tags}} = Mutagen.read(Path.join(root.path, "Blackjazz/01.flac"))
    assert tags["genre"] == ["loud"] or tags["GENRE"] == ["loud"]
  end

  test "Tag History lists changes, and can show only those still waiting", %{
    admin: admin,
    root: root
  } do
    edit_elsewhere!(root, "Blackjazz/01.flac", %{"genre" => "Jazz Metal"})
    scan!(admin, root)

    assert {:ok, %{entries: [%TagChange{kind: :outside_edit}], total: 1}} =
             Tagging.list_changes(scope_fixture(:viewer))

    assert {:ok, %{entries: [], total: 0}} =
             Tagging.list_changes(scope_fixture(:viewer), filter: :unwritten)
  end
end
