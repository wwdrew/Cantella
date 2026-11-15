defmodule SongOrbitWeb.Catalogue.ReleaseMoveTest do
  use SongOrbitWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import SongOrbit.AccountsFixtures
  import SongOrbit.AudioFixtures

  alias SongOrbit.{Library, Repo}
  alias SongOrbit.Catalogue.Release

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    admin = scope_fixture(:admin)

    {:ok, root} =
      Library.create_storage_root(admin, %{
        name: "Music #{System.unique_integer([:positive])}",
        path: dir
      })

    # One album caught as two Releases by a typo in the year.
    for {rel, date, title, n, seconds} <- [
          {"A/01.flac", "1990", "Cowboys from Hell", "1", 0.1},
          {"A/02.flac", "1990", "Primal Concrete Sledge", "2", 0.2},
          {"B/03.flac", "1909", "Psycho Holiday", "3", 0.3}
        ] do
      audio_file!(Path.join(dir, rel),
        tags: %{
          artist: "Pantera",
          album: "Cowboys from Hell",
          date: date,
          title: title,
          track: n
        },
        seconds: seconds
      )
    end

    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)

    %{
      good: Repo.get_by!(Release, year: 1990),
      typo: Repo.get_by!(Release, year: 1909)
    }
  end

  describe "as an Editor" do
    setup :log_in_editor

    test "merges a Release into another after a preview, then undoes it", %{
      conn: conn,
      good: good,
      typo: typo
    } do
      {:ok, page, _html} = live(conn, ~p"/releases/#{typo.id}")

      assert {:error, {:live_redirect, %{to: to}}} =
               page |> element("#move-tracks") |> render_click()

      {:ok, view, _html} = live(conn, to)

      # The same artist's other Release is offered before anything is typed.
      assert has_element?(view, "#move-to-#{good.id}")

      view |> element("#select-all") |> render_click()
      view |> form("#move-form", move: %{to: good.id}) |> render_submit()

      assert has_element?(
               view,
               "#move-summary",
               "Merged Cowboys from Hell into Cowboys from Hell"
             )

      assert has_element?(view, "#tag-preview", "1909")
      refute has_element?(view, "#preview-warnings")

      # A view of the source left open follows the tracks to where they went.
      {:ok, source, _html} = live(conn, ~p"/releases/#{typo.id}")

      assert {:error, {:live_redirect, %{to: landed}}} =
               view |> element("#write-tags") |> render_click()

      assert landed == ~p"/releases/#{good.id}"
      Oban.drain_queue(queue: :tags)

      assert_redirect(source, ~p"/releases/#{good.id}")
      refute Repo.get(Release, typo.id)

      {:ok, page, _html} = live(conn, landed)
      assert has_element?(page, "#tag-change-status", "Merged")
      assert render(page) =~ "Psycho Holiday"

      assert {:error, {:live_redirect, %{to: undo}}} =
               page |> element("#undo-change") |> render_click()

      {:ok, view, _html} = live(conn, undo)
      assert has_element?(view, "#tag-preview", "1909")
      {:error, {:live_redirect, _}} = view |> element("#write-tags") |> render_click()
      Oban.drain_queue(queue: :tags)

      assert Repo.get_by(Release, year: 1909)
    end

    test "splitting into a new Release can't land back in its source", %{conn: conn, good: good} do
      {:ok, view, _html} = live(conn, ~p"/releases/#{good.id}/move")
      [first | _] = Repo.preload(good, :tracks).tracks

      view
      |> form("#move-form", move: %{tracks: [first.id], to: "new"})
      |> render_change()

      assert has_element?(view, "#new-release")

      view
      |> form("#move-form", move: %{tracks: [first.id], to: "new"})
      |> render_submit()

      assert has_element?(view, "#preview-blocked", "These would stay in Cowboys from Hell")
      refute has_element?(view, "#write-tags")
    end
  end

  test "Viewers can't move tracks", %{conn: conn, good: good} do
    %{conn: conn} = log_in_viewer(%{conn: conn})
    {:ok, page, _html} = live(conn, ~p"/releases/#{good.id}")
    refute has_element?(page, "#move-tracks")
    assert {:error, {:redirect, _}} = live(conn, ~p"/releases/#{good.id}/move")
  end
end
