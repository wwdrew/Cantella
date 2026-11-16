defmodule SongOrbitWeb.TrackSuggestionsLiveTest do
  # Tokens and contacts are app-wide config, so these run apart from async tests.
  use SongOrbitWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import SongOrbit.AccountsFixtures
  import SongOrbit.AudioFixtures
  import SongOrbit.DiscogsFixtures
  import SongOrbit.MusicBrainzFixtures

  alias SongOrbit.{Library, Repo}
  alias SongOrbit.Catalogue.{Release, Track}

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    connect_discogs()
    stub_discogs()
    connect_musicbrainz()
    stub_musicbrainz()
    admin = scope_fixture(:admin)

    {:ok, root} =
      Library.create_storage_root(admin, %{
        name: "Music #{System.unique_integer([:positive])}",
        path: dir
      })

    for {n, title} <- [{1, "Madness"}, {2, "Fisheye"}] do
      audio_file!(Path.join([dir, "cd", "#{n}.flac"]),
        tags: %{
          "album_artist" => "Shining",
          "artist" => "Shining",
          "album" => "Blackjazz",
          "date" => "2010",
          "DISCOGS" => "2131338",
          "MUSICBRAINZ_ALBUMID" => blackjazz_cd(),
          "title" => title,
          "track" => "#{n}"
        },
        seconds: n / 10
      )
    end

    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)
    Oban.drain_queue(queue: :discogs, with_safety: false, with_recursion: true)
    Oban.drain_queue(queue: :musicbrainz, with_safety: false, with_recursion: true)

    %{
      cd: Repo.get_by!(Release, title: "Blackjazz"),
      madness: Repo.get_by!(Track, title: "Madness")
    }
  end

  setup :log_in_editor

  test "a Track's title is picked from the sources and previewed", %{
    conn: conn,
    cd: cd,
    madness: madness
  } do
    {:ok, page, _html} = live(conn, ~p"/releases/#{cd.id}")
    row = "#suggested-track-#{madness.id}-title"
    assert has_element?(page, "#{row}[data-kind=conflict]", "the sources disagree")

    assert has_element?(
             page,
             "#{row} [data-option=musicbrainz]",
             "The Madness and the Damage Done"
           )

    {:ok, editor, _html} =
      page
      |> form("#suggested-form", choose: %{"track:#{madness.id}:title" => "musicbrainz"})
      |> render_submit()
      |> follow_redirect(conn)

    assert has_element?(editor, "#tag-preview", "The Madness and the Damage Done")
  end

  test "Keep mine on a Track", %{conn: conn, cd: cd, madness: madness} do
    {:ok, page, _html} = live(conn, ~p"/releases/#{cd.id}")
    row = "#suggested-track-#{madness.id}-title"
    page |> element("#{row} button", "Keep mine") |> render_click()
    refute has_element?(page, row)
  end
end
