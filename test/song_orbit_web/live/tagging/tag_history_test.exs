defmodule SongOrbitWeb.Tagging.TagHistoryTest do
  use SongOrbitWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import SongOrbit.AccountsFixtures
  import SongOrbit.AudioFixtures

  alias SongOrbit.{Catalogue, Library, Repo, Tagging}
  alias SongOrbit.Catalogue.Release
  alias SongOrbit.Library.AudioFile
  alias SongOrbit.Tagging.TagChange

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    admin = scope_fixture(:admin)

    {:ok, root} =
      Library.create_storage_root(admin, %{
        name: "Music #{System.unique_integer([:positive])}",
        path: dir
      })

    for n <- 1..2 do
      tags = %{artist: "Shining", album: "Blackjazz", title: "T#{n}", track: "#{n}"}
      audio_file!(Path.join(dir, "Blackjazz/0#{n}.flac"), tags: tags, seconds: n / 10)
    end

    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)

    editor = scope_fixture(:editor)
    {:ok, release} = Catalogue.get_release(editor, Repo.one!(Release).id)

    {:ok, plan} =
      Tagging.plan(editor, release, %{release: %{album_artist: "Shining"}, tracks: %{}})

    {:ok, change} = Tagging.create_change(editor, release, plan)
    Oban.drain_queue(queue: :tags)

    %{change: Repo.reload!(change), release: release}
  end

  describe "as a Viewer" do
    setup :log_in_viewer

    test "Tag History lists every change; the sidebar links to it", %{conn: conn, change: change} do
      {:ok, view, _html} = live(conn, ~p"/tags/history")
      assert has_element?(view, ~s(#nav-tag-history[aria-current="page"]))
      assert has_element?(view, "#change-#{change.id}", "Blackjazz: album artist")
      assert has_element?(view, "#change-#{change.id}", "2 written")

      view |> element("#filter-unwritten") |> render_click()
      assert has_element?(view, "#history-empty", "Every change has reached its files")
    end

    test "a Tag Change shows each file's field diff, without Undo", %{conn: conn, change: change} do
      {:ok, view, _html} = live(conn, ~p"/tags/changes/#{change.id}")
      assert has_element?(view, "#change-files", "Blackjazz/01.flac")
      assert has_element?(view, "#change-files", "Shining")
      refute has_element?(view, "#undo-this-change")
    end

    test "a written file's page shows the write and links to its change", %{
      conn: conn,
      change: change
    } do
      file = Repo.get_by!(AudioFile, relative_path: "Blackjazz/01.flac")
      {:ok, view, _html} = live(conn, ~p"/library/files/#{file.id}")

      assert has_element?(
               view,
               ~s(#history [data-kind="tags_written"]),
               "Tags written by SongOrbit"
             )

      assert has_element?(view, ~s(#history a[href="/tags/changes/#{change.id}"]))
    end
  end

  describe "as an Editor" do
    setup :log_in_editor

    test "undoes a change from its page, after a preview", %{conn: conn, change: change} do
      {:ok, view, _html} = live(conn, ~p"/tags/changes/#{change.id}")
      view |> element("#undo-this-change") |> render_click()
      assert has_element?(view, "#tag-preview", "2 files will change")

      assert {:error, {:live_redirect, %{to: "/tags/changes/" <> undo_id}}} =
               view |> element("#write-tags") |> render_click()

      Oban.drain_queue(queue: :tags)
      assert %TagChange{kind: :undo, status: :completed} = Repo.get!(TagChange, undo_id)
    end
  end
end
