defmodule CantellaWeb.IssuesLiveTest do
  use CantellaWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Cantella.AudioFixtures

  alias Cantella.{Library, Repo}
  alias Cantella.Catalogue.{Artist, Release}

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    admin = Cantella.AccountsFixtures.scope_fixture(:admin)
    {:ok, root} = Library.create_storage_root(admin, %{name: "Music", path: dir})

    # Folders the Naming Pattern wouldn't give: File names to fix.
    for {album, folder} <- [{"Blackjazz", "rips/bj"}, {"Grindstone", "rips/gs"}], n <- [1, 2] do
      audio_file!(Path.join([dir, folder, "track#{n}.flac"]),
        tags: %{
          artist: "Shining",
          album_artist: "Shining",
          album: album,
          date: "2010",
          title: "T#{n}",
          track: n
        },
        seconds: 0.1 * n
      )
    end

    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)

    %{
      artist: Repo.get_by!(Artist, name: "Shining"),
      blackjazz: Repo.get_by!(Release, title: "Blackjazz")
    }
  end

  describe "as an Editor" do
    setup :log_in_editor

    test "an Artist's Issues tab lists every Release with something to fix", %{
      conn: conn,
      artist: artist,
      blackjazz: blackjazz
    } do
      {:ok, view, _html} = live(conn, ~p"/artists/#{artist.id}")
      refute has_element?(view, "#artist-issues-list-loading")

      view |> element("#artist-tab-issues") |> render_click()
      assert_patch(view, ~p"/artists/#{artist.id}?tab=issues")
      render_async(view)

      names = "#artist-issues-list-file_names"
      assert has_element?(view, names, "File names")
      assert has_element?(view, ~s(#{names} [data-release="#{blackjazz.id}"]), "Blackjazz")
      assert has_element?(view, "#{names} li[data-release]", "Grindstone")

      assert has_element?(
               view,
               ~s(#{names} a[href="/releases/#{blackjazz.id}?tab=files"]),
               "Blackjazz"
             )
    end

    test "an Artist's tags are fixed across all their Releases in one go", %{
      conn: conn,
      artist: artist,
      tmp_dir: dir
    } do
      {:ok, view, _html} = live(conn, ~p"/artists/#{artist.id}?tab=issues")
      render_async(view)

      row = "#artist-fields-album_artist_sort"
      # Empty everywhere and nothing linked to say otherwise: listed, not flagged.
      assert has_element?(view, ~s(#{row}[data-needs-fix="false"]))
      assert has_element?(view, ~s(#{row} [data-value=""]), "×4")

      view |> element("#{row}-fix") |> render_click()

      # Typing a value previews it in the row; the rest of the list stays.
      view
      |> form("#{row}-form", %{"choice" => "__other", "other" => "Shining"})
      |> render_change()

      assert has_element?(view, "#{row}-write", "Write 4 files")
      assert has_element?(view, "#{row}-preview li[data-file]", "empty → Shining")
      assert has_element?(view, "#artist-fields-artist")

      view |> form("#{row}-form") |> render_submit()
      render_async(view)

      # Being written: it says so, and can't be fixed again meanwhile.
      assert has_element?(view, ~s(#{row}[data-writing="true"]))
      assert has_element?(view, "#{row}-writing", "Writing 0 of 4")
      refute has_element?(view, "#{row}-fix")

      Oban.drain_queue(queue: :tags)

      # It looks again by itself, and shows the field done.
      Process.sleep(150)
      render_async(view)
      assert has_element?(view, ~s(#{row}[data-writing="false"]))
      assert has_element?(view, ~s(#{row} [data-value="Shining"]), "×4")

      for folder <- ["rips/bj", "rips/gs"], n <- [1, 2] do
        {:ok, %{tags: tags}} =
          Cantella.Media.Mutagen.read(Path.join([dir, folder, "track#{n}.flac"]))

        assert Map.new(tags, fn {k, v} -> {String.downcase(k), v} end)["albumartistsort"] == [
                 "Shining"
               ]
      end

      # Writing reloads the page; let it finish before the test ends.
      render_async(view)

      {:ok, history, _html} = live(conn, ~p"/tags/history")
      assert render(history) =~ "Bulk edit"
      assert render(history) =~ "Album artist sort set to Shining on Shining"
    end

    test "Fix opens with the best value chosen and previewed", %{conn: conn, artist: artist} do
      {:ok, view, _html} = live(conn, ~p"/artists/#{artist.id}?tab=issues")
      render_async(view)

      # Every file says Shining, so that's chosen; nothing would change.
      view |> element("#artist-fields-album_artist-fix") |> render_click()

      assert has_element?(
               view,
               ~s(#artist-fields-album_artist-form input[value="Shining"][checked])
             )

      assert has_element?(
               view,
               "#artist-fields-album_artist-form",
               "Every file already has that value."
             )
    end

    test "a Release's Issues tab lists only its own, and its chips open it", %{
      conn: conn,
      blackjazz: blackjazz
    } do
      {:ok, view, _html} = live(conn, ~p"/releases/#{blackjazz.id}")
      assert has_element?(view, ~s(#chip-naming[href="/releases/#{blackjazz.id}?tab=issues"]))

      view |> element("#chip-naming") |> render_click()
      render_async(view)

      assert has_element?(view, "#release-issues-file_names", "File names")
      refute has_element?(view, "#release-issues li[data-release]", "Grindstone")
      assert has_element?(view, "#release-tab-issues", "2")
    end

    test "landing straight on the Issues tab looks for them", %{conn: conn, artist: artist} do
      {:ok, view, _html} = live(conn, ~p"/artists/#{artist.id}?tab=issues")
      render_async(view)
      assert has_element?(view, "#artist-issues-list-file_names")
    end
  end

  describe "as a Viewer" do
    setup :log_in_viewer

    test "sees the values but can't fix them", %{conn: conn, artist: artist} do
      {:ok, view, _html} = live(conn, ~p"/artists/#{artist.id}?tab=issues")
      render_async(view)

      assert has_element?(view, "#artist-fields-album_artist_sort")
      refute has_element?(view, "#artist-fields-album_artist_sort-fix")
    end
  end
end
