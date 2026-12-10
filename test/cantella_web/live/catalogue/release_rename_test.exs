defmodule CantellaWeb.Catalogue.ReleaseRenameTest do
  use CantellaWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures

  alias Cantella.{Library, Renaming, Repo}
  alias Cantella.Catalogue.Release

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    admin = scope_fixture(:admin)

    {:ok, root} =
      Library.create_storage_root(admin, %{
        name: "Music #{System.unique_integer([:positive])}",
        path: dir
      })

    for {title, n, seconds} <- [{"Speed of Life", "1", 0.1}, {"Breaking Glass", "2", 0.2}] do
      audio_file!(Path.join(dir, "low/#{n}.flac"),
        tags: %{artist: "David Bowie", album: "Low", date: "1977", title: title, track: n},
        seconds: seconds
      )
    end

    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)

    %{root: root, release: Repo.get_by!(Release, title: "Low")}
  end

  describe "as an Editor" do
    setup :log_in_editor

    test "saves a naming pattern on the Release, and the preview and the nag use it", %{
      conn: conn,
      release: release
    } do
      {:ok, page, _html} = live(conn, ~p"/releases/#{release.id}?panel=rename")
      assert has_element?(page, "#save-pattern[disabled]")

      custom = "%artist%/%album% (Custom Remaster)/$num(%tracknumber%,2) %title%"
      page |> form("#rename-form", pattern: custom) |> render_change()

      assert has_element?(
               page,
               "#rename-files",
               "David Bowie/Low (Custom Remaster)/01 Speed of Life.flac"
             )

      page |> element("#save-pattern") |> render_click()
      assert Repo.reload!(release).naming_pattern == custom

      # Back on the page it's still there, and clearing it previews the usual one.
      {:ok, page, _html} = live(conn, ~p"/releases/#{release.id}?panel=rename")
      assert has_element?(page, "#rename-advanced[open]")
      assert has_element?(page, "#rename-files", "Low (Custom Remaster)")

      page |> form("#rename-form", pattern: "") |> render_change()
      refute has_element?(page, "#rename-files", "Custom Remaster")

      page |> element("#clear-pattern") |> render_click()
      assert Repo.reload!(release).naming_pattern == nil
    end

    test "previews, renames, and undoes from the release page", %{
      conn: conn,
      root: root,
      release: release
    } do
      {:ok, page, _html} = live(conn, ~p"/releases/#{release.id}")
      assert has_element?(page, "#naming-note", "2 file names don't match your Naming Pattern")

      # Opens in place on the Release page.
      page |> element("#rename-release") |> render_click()
      rename_page = page

      assert has_element?(rename_page, "#rename-files", "low/1.flac")
      assert has_element?(rename_page, "#rename-files", "David Bowie/Low/01 Speed of Life.flac")

      # A one-off pattern previews as it's typed; a broken one says why.
      rename_page |> form("#rename-form", pattern: "$nope(x)") |> render_change()
      assert has_element?(rename_page, "#rename-error", "$nope isn't supported")
      rename_page |> form("#rename-form", pattern: "") |> render_change()

      rename_page |> element("#rename-files-button") |> render_click()
      refute has_element?(page, "#rename-panel")

      Oban.drain_queue(queue: :tags)
      assert has_element?(page, "#rename-status[data-status=completed]", "Renamed 2 files.")
      refute has_element?(page, "#naming-note")
      assert File.exists?(Path.join(root.path, "David Bowie/Low/02 Breaking Glass.flac"))

      {:ok, undo_page, _html} =
        page |> element("#undo-rename") |> render_click() |> follow_redirect(conn)

      assert has_element?(undo_page, "#rename-files", "→ low/1.flac")

      {:ok, undone, _html} =
        undo_page |> element("#rename-files-button") |> render_click() |> follow_redirect(conn)

      Oban.drain_queue(queue: :tags)
      assert has_element?(undone, "#rename-status[data-status=completed]")
      assert File.exists?(Path.join(root.path, "low/1.flac"))

      {:ok, history, _html} = live(conn, ~p"/renames")
      assert has_element?(history, "#renames li", "Undid renaming Low: 2 files")
      assert has_element?(history, "#renames li", "Low: 2 files")
    end

    test "an interrupted Rename shows in Needs attention and can be finished", %{
      conn: conn,
      release: release
    } do
      editor = scope_fixture(:editor)
      {:ok, release} = Cantella.Catalogue.get_release(editor, release.id)
      {:ok, plan} = Renaming.plan(editor, release)
      {:ok, rename} = Renaming.create(editor, release, plan)
      Repo.update!(Ecto.Changeset.change(rename, status: :running))
      Renaming.recover_interrupted(DateTime.add(DateTime.utc_now(), 60))

      {:ok, overview, _html} = live(conn, ~p"/")
      render_async(overview, 5_000)
      assert has_element?(overview, "#attention-interrupted-renames", "Interrupted renames")

      {:ok, page, _html} = live(conn, ~p"/renames/#{rename.id}")
      assert has_element?(page, "#rename-interrupted")
      page |> element("#finish-rename") |> render_click()
      Oban.drain_queue(queue: :tags)

      assert has_element?(page, "#rename-status[data-status=completed]")
      {:ok, overview, _html} = live(conn, ~p"/")
      render_async(overview, 5_000)
      refute has_element?(overview, "#attention-interrupted-renames")
    end
  end

  describe "as a Viewer" do
    setup :log_in_viewer

    test "sees the note, but can't rename", %{conn: conn, release: release} do
      {:ok, page, _html} = live(conn, ~p"/releases/#{release.id}")
      assert has_element?(page, "#naming-note")
      refute has_element?(page, "#rename-release")
      assert {:error, {:redirect, _}} = live(conn, ~p"/releases/#{release.id}/rename")

      {:ok, page, _html} = live(conn, ~p"/releases/#{release.id}?panel=rename")
      refute has_element?(page, "#rename-panel")
    end
  end
end
