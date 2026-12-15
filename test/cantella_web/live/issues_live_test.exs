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

    # Folders the Naming Pattern wouldn't give (file names to fix), and
    # Blackjazz's genre differing between its files.
    for {album, folder, genres} <- [
          {"Blackjazz", "rips/bj", ["Metal", "Jazz"]},
          {"Grindstone", "rips/gs", ["Jazz", "Jazz"]}
        ],
        {genre, n} <- Enum.with_index(genres, 1) do
      audio_file!(Path.join([dir, folder, "track#{n}.flac"]),
        tags: %{
          artist: "Shining",
          album_artist: "Shining",
          # Only on some files, so that's a second field to fix.
          ALBUMARTISTSORT: if(n == 1, do: "Shining"),
          album: album,
          date: "2010",
          genre: genre,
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
      blackjazz: Repo.get_by!(Release, title: "Blackjazz"),
      grindstone: Repo.get_by!(Release, title: "Grindstone")
    }
  end

  defp card(release), do: "#artist-issues-list-#{release.id}"

  describe "as an Editor" do
    setup :log_in_editor

    test "an Artist's Issues: only what's wrong, each Release as a card with its problems", %{
      conn: conn,
      artist: artist,
      blackjazz: blackjazz,
      grindstone: grindstone
    } do
      {:ok, view, _html} = live(conn, ~p"/artists/#{artist.id}")
      refute has_element?(view, "#artist-issues-list-loading")

      view |> element("#artist-tab-issues") |> render_click()
      assert_patch(view, ~p"/artists/#{artist.id}?tab=issues")
      render_async(view)

      # Fields every file agrees on aren't listed anywhere.
      refute has_element?(view, "#artist-fields-album_artist")
      assert has_element?(view, ~s(#artist-fields-genre[data-needs-fix="true"]))

      assert has_element?(view, "#artist-issues", "2 Releases need fixing")
      assert has_element?(view, "#{card(blackjazz)} header", "Blackjazz")
      assert has_element?(view, "#{card(blackjazz)} header", "2010")
      assert has_element?(view, "#{card(blackjazz)}-fields-genre", "Metal")
      assert has_element?(view, "#{card(blackjazz)}-file_names", "2 files not named")
      refute has_element?(view, "#{card(grindstone)}-fields-genre")
      assert has_element?(view, "#{card(grindstone)}-file_names")
    end

    test "a Release's files are renamed from its card, without leaving the page", %{
      conn: conn,
      artist: artist,
      grindstone: grindstone,
      tmp_dir: dir
    } do
      {:ok, view, _html} = live(conn, ~p"/artists/#{artist.id}?tab=issues")
      render_async(view)

      view |> element("#{card(grindstone)}-file_names-toggle") |> render_click()
      assert has_element?(view, "#{card(grindstone)}-rename-preview", "2 files move")
      assert has_element?(view, "#{card(grindstone)}-rename-preview", "rips/gs/track1.flac")

      view |> element("#{card(grindstone)}-rename-go") |> render_click()
      assert has_element?(view, "#{card(grindstone)}-file_names-busy", "Renaming…")
      assert has_element?(view, "#{card(grindstone)}-rename-progress", "0 of 2")

      Oban.drain_queue(queue: :tags)
      Process.sleep(150)
      render_async(view)

      refute has_element?(view, "#{card(grindstone)}-file_names")
      assert File.exists?(Path.join([dir, "Shining", "Grindstone", "01 T1.flac"]))
    end

    test "a Release's own file naming is set and saved in its card, then its files follow it", %{
      conn: conn,
      artist: artist,
      grindstone: grindstone,
      tmp_dir: dir
    } do
      {:ok, view, _html} = live(conn, ~p"/artists/#{artist.id}?tab=issues")
      render_async(view)
      row = card(grindstone)

      view |> element("#{row}-file_names-toggle") |> render_click()
      assert has_element?(view, "#{row}-rename-preview", "Shining/Grindstone/01 T1.flac")
      # The pattern field stays out of the way until Advanced is opened.
      refute has_element?(view, "#{row}-rename-form")
      refute has_element?(view, "#{row}-save-pattern")
      view |> element("#{row}-advanced-toggle") |> render_click()
      assert has_element?(view, "#{row}-rename-form")
      refute has_element?(view, "#{row}-save-pattern")

      # A guide to the syntax, what each variable gives here, and Picard's docs.
      assert has_element?(view, "#{row}-naming-help", "%album%")
      assert has_element?(view, "#{row}-naming-help", "Grindstone")
      assert has_element?(view, "#{row}-naming-help a[href*='picard-docs.musicbrainz.org']")

      view |> element("#{row}-start-pattern") |> render_click()
      assert render(view) =~ "$if2(%albumartist%,%artist%)"
      refute has_element?(view, "#{row}-start-pattern")

      custom = "%albumartist%/%album% (Custom Remaster)/$num(%tracknumber%,2) %title%"
      view |> form("#{row}-rename-form", pattern: custom) |> render_change()

      assert has_element?(
               view,
               "#{row}-rename-preview",
               "Shining/Grindstone (Custom Remaster)/01 T1.flac"
             )

      assert has_element?(view, "#{row}-rename-go")
      view |> element("#{row}-save-pattern") |> render_click()
      assert Repo.reload!(grindstone).naming_pattern == custom
      assert has_element?(view, "#{row}-clear-pattern")

      view |> element("#{row}-rename-go") |> render_click()
      Oban.drain_queue(queue: :tags)
      Process.sleep(150)
      render_async(view)

      assert File.exists?(
               Path.join([dir, "Shining", "Grindstone (Custom Remaster)", "01 T1.flac"])
             )

      # It matches its own pattern now, so it's no longer an Issue.
      refute has_element?(view, "#{row}-file_names")
    end

    test "fixing a field across the Artist shows in every Release's card", %{
      conn: conn,
      artist: artist,
      blackjazz: blackjazz,
      tmp_dir: dir
    } do
      {:ok, view, _html} = live(conn, ~p"/artists/#{artist.id}?tab=issues")
      render_async(view)

      # Jazz is on most files, so it's chosen and previewed already.
      view |> element("#artist-fields-genre-toggle") |> render_click()
      assert has_element?(view, ~s(#artist-fields-genre-form input[value="Jazz"][checked]))
      assert has_element?(view, "#artist-fields-genre-write", "Write 1 file")

      view |> form("#artist-fields-genre-form") |> render_submit()
      render_async(view)

      # Being written: it says so, can't be fixed again meanwhile, and the
      # Release's card below agrees.
      assert has_element?(view, "#artist-fields-genre-writing", "Writing 0 of 1")
      refute has_element?(view, "#artist-fields-genre-toggle")
      assert has_element?(view, ~s(#{card(blackjazz)}-fields-genre[data-writing="true"]))

      Oban.drain_queue(queue: :tags)
      Process.sleep(150)
      render_async(view)

      refute has_element?(view, "#artist-fields-genre")
      {:ok, %{tags: tags}} = Cantella.Media.Mutagen.read(Path.join([dir, "rips/bj/track1.flac"]))
      assert Map.new(tags, fn {k, v} -> {String.downcase(k), v} end)["genre"] == ["Jazz"]

      {:ok, history, _html} = live(conn, ~p"/tags/history")
      assert render(history) =~ "Bulk edit"
    end

    test "every field that needs a fix can be opened and written together", %{
      conn: conn,
      artist: artist
    } do
      {:ok, view, _html} = live(conn, ~p"/artists/#{artist.id}?tab=issues")
      render_async(view)

      # Offered only when more than one field needs a fix.
      assert has_element?(view, "#artist-fields-open-all")

      view |> element("#artist-fields-open-all") |> render_click()
      assert has_element?(view, "#artist-fields-write-all")
      assert has_element?(view, ~s(#artist-fields [data-open="true"]))

      # Said in plain words: what's filled in, what's replaced, what's left.
      assert has_element?(
               view,
               "#artist-fields-genre-what",
               "Changes 1 file from “Metal” to “Jazz”"
             )

      assert has_element?(view, "#artist-fields-genre-what", "3 files already say that")

      assert has_element?(
               view,
               "#artist-fields-album_artist_sort-what",
               "Fills in the 2 files that have nothing"
             )

      assert has_element?(
               view,
               "#artist-fields-all-says",
               "1 value that's already there is replaced"
             )

      view |> element("#artist-fields-write-all") |> render_click()
      render_async(view)
      assert has_element?(view, ~s(#artist-fields [data-writing="true"]))
      refute has_element?(view, "#artist-fields-write-all")
    end

    test "lines open and close on their own chevrons, any number at once", %{
      conn: conn,
      artist: artist,
      blackjazz: blackjazz,
      grindstone: grindstone
    } do
      {:ok, view, _html} = live(conn, ~p"/artists/#{artist.id}?tab=issues")
      render_async(view)

      view |> element("#artist-fields-genre-toggle") |> render_click()
      view |> element("#{card(blackjazz)}-file_names-toggle") |> render_click()
      view |> element("#{card(grindstone)}-file_names-toggle") |> render_click()

      # Opening one never closes another.
      assert has_element?(view, ~s(#artist-fields-genre[data-open="true"]))
      assert has_element?(view, "#artist-fields-genre-form")
      assert has_element?(view, "#{card(blackjazz)}-rename-preview")
      assert has_element?(view, "#{card(grindstone)}-rename-preview")

      view |> element("#{card(blackjazz)}-file_names-toggle") |> render_click()
      refute has_element?(view, "#{card(blackjazz)}-rename-preview")
      assert has_element?(view, "#{card(grindstone)}-rename-preview")
      assert has_element?(view, "#artist-fields-genre-form")
    end

    test "a Release's page lists what to fix, and shows one at a time", %{
      conn: conn,
      blackjazz: blackjazz
    } do
      {:ok, view, _html} = live(conn, ~p"/releases/#{blackjazz.id}")
      issues = "#release-issues-#{blackjazz.id}"
      view |> element("#{issues}-file_names-toggle") |> render_click()
      assert_patch(view, ~p"/releases/#{blackjazz.id}?fix=file_names")

      assert has_element?(view, ~s(#{issues}-file_names-toggle[aria-current="true"]))
      assert has_element?(view, "#{issues}-file_names-body")
      # Only the one open.
      refute has_element?(view, "#{issues}-fields-genre")
      view |> element("#{issues}-fields-toggle") |> render_click()
      assert has_element?(view, "#{issues}-fields-genre")
      refute has_element?(view, "#{issues}-file_names-body")
    end
  end

  describe "as a Viewer" do
    setup :log_in_viewer

    test "sees what's wrong but can't fix it", %{conn: conn, artist: artist, blackjazz: blackjazz} do
      {:ok, view, _html} = live(conn, ~p"/artists/#{artist.id}?tab=issues")
      render_async(view)

      assert has_element?(view, "#artist-fields-genre")
      refute has_element?(view, "#artist-fields-genre-toggle")
      assert has_element?(view, "#{card(blackjazz)}-file_names")
    end
  end
end
