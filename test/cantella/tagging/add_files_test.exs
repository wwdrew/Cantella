defmodule Cantella.Tagging.AddFilesTest do
  use CantellaWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures
  import Ecto.Query

  alias Cantella.{Catalogue, Library, Repo}
  alias Cantella.Catalogue.Release
  alias Cantella.Library.AudioFile
  alias Cantella.Media.Mutagen
  alias Cantella.Tagging.{Move, Revert}

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    admin = scope_fixture(:admin)

    {:ok, root} =
      Library.create_storage_root(admin, %{
        name: "Books #{System.unique_integer([:positive])}",
        path: dir
      })

    for n <- 1..2 do
      audio_file!(Path.join(dir, "Guide/CD1/0#{n} Track #{n}.flac"),
        tags: %{
          album: "Primary Phase",
          album_artist: "Douglas Adams",
          artist: "Douglas Adams",
          title: "Track #{n}",
          date: "2018-09-20",
          track: "#{n}"
        },
        seconds: n / 10
      )
    end

    # No album tags: in no album until added. The second has no track number.
    audio_file!(Path.join(dir, "Guide/CD4/01 Unknown Title.flac"),
      tags: %{track: "1"},
      seconds: 0.3
    )

    audio_file!(Path.join(dir, "Guide/CD4/02 Unknown Title.flac"), tags: %{}, seconds: 0.4)
    audio_file!(Path.join(dir, "Elsewhere/note.flac"), tags: %{}, seconds: 0.5)

    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)

    editor = scope_fixture(:editor)
    [%{id: id}] = Repo.all(from r in Release, where: r.title == "Primary Phase")
    {:ok, release} = Catalogue.get_release(editor, id)

    %{dir: dir, editor: editor, release: release}
  end

  test "lists folders of loose files, the nearest first", %{editor: editor, release: release} do
    assert {:ok, [first, second]} = Move.loose_folders(editor, release)
    assert %{folder: "Guide/CD4", count: 2, disc: 4} = first
    assert %{folder: "Elsewhere", disc: nil} = second

    assert {:ok, [%{folder: "Elsewhere"}]} = Move.loose_folders(editor, release, search: "else")
  end

  test "writes the album to a folder's files, and they become its disc", %{
    editor: editor,
    release: release,
    dir: dir
  } do
    {:ok, [folder, _]} = Move.loose_folders(editor, release)
    assert {:ok, plan} = Move.plan_add(editor, release, %{folder: folder.id, disc: 4})
    Repo.delete_all(Oban.Job)
    assert plan.blocked == nil
    assert plan.warnings == []
    assert length(plan.files) == 2

    assert {:ok, _} = Move.add(editor, release, plan)
    Oban.drain_queue(queue: :tags)

    # The new disc's rip log gets looked for.
    assert Repo.exists?(
             from j in Oban.Job,
               where: j.worker == "Cantella.RipLogs.Worker" and j.args["task"] == "sweep"
           )

    assert {:ok, %{tags: tags}} = Mutagen.read(Path.join(dir, "Guide/CD4/02 Unknown Title.flac"))
    tags = Map.new(tags, fn {k, v} -> {String.downcase(k), v} end)
    assert tags["album"] == ["Primary Phase"]
    assert tags["albumartist"] == ["Douglas Adams"]
    assert tags["artist"] == ["Douglas Adams"]
    assert tags["discnumber"] == ["4"]
    assert tags["tracknumber"] == ["2"]

    {:ok, after_add} = Catalogue.get_release(editor, release.id)

    assert after_add.tracks |> Enum.map(&{&1.disc_number, &1.track_number}) |> Enum.sort() ==
             [{1, 1}, {1, 2}, {4, 1}, {4, 2}]

    assert [%{relative_path: "Elsewhere/note.flac"}] =
             Repo.all(from f in AudioFile, where: is_nil(f.track_id))
  end

  test "undoing it takes them out again", %{editor: editor, release: release} do
    {:ok, [folder, _]} = Move.loose_folders(editor, release)
    {:ok, plan} = Move.plan_add(editor, release, %{folder: folder.id, disc: 4})
    {:ok, change} = Move.add(editor, release, plan)
    Oban.drain_queue(queue: :tags)

    ref = {:change, change.id}
    {:ok, undo} = Revert.plan(editor, ref, {:undo, change.id})
    {:ok, _} = Revert.create(editor, ref, undo)
    Oban.drain_queue(queue: :tags)

    {:ok, after_undo} = Catalogue.get_release(editor, release.id)
    assert length(after_undo.tracks) == 2
    assert Repo.aggregate(from(f in AudioFile, where: is_nil(f.track_id)), :count) == 3
  end

  test "warns when the disc's places are taken", %{editor: editor, release: release} do
    {:ok, [folder, _]} = Move.loose_folders(editor, release)
    assert {:ok, plan} = Move.plan_add(editor, release, %{folder: folder.id, disc: 1})
    assert Enum.any?(plan.warnings, &(&1 =~ "share positions"))
  end

  test "a made-up folder adds nothing", %{editor: editor, release: release} do
    assert {:ok, plan} = Move.plan_add(editor, release, %{folder: "nonsense", disc: nil})
    assert plan.blocked =~ "Choose a folder"
  end

  test "adding from the Release page", %{conn: conn, release: release} do
    user = user_fixture(:editor)
    conn = log_in_user(conn, user)
    {:ok, view, _} = live(conn, ~p"/releases/#{release.id}?panel=add")

    {:ok, [folder, _]} = Move.loose_folders(scope_fixture(:editor), release)

    view |> form("#add-form") |> render_change(%{"add" => %{"folder" => folder.id}})
    assert has_element?(view, "#add-disc[value='4']")

    view |> form("#add-form") |> render_submit(%{"add" => %{"folder" => folder.id}})
    assert has_element?(view, "#add-summary", "as disc 4")
  end
end
