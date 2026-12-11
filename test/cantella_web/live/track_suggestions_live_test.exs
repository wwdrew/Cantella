defmodule CantellaWeb.TrackSuggestionsLiveTest do
  # Tokens and contacts are app-wide config, so these run apart from async tests.
  use CantellaWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures
  import Cantella.DiscogsFixtures
  import Cantella.MusicBrainzFixtures

  alias Cantella.{Library, Repo}
  alias Cantella.Catalogue.{Release, Track}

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

  test "a Track's title comes from the Main source and is previewed", %{
    conn: conn,
    cd: cd,
    madness: madness
  } do
    {:ok, page, _html} = live(conn, ~p"/releases/#{cd.id}")
    row = "#suggested-track-#{madness.id}-title"
    refute has_element?(page, "#{row}[data-kind=conflict]")
    assert has_element?(page, row, "The Madness and the Damage Done")

    page
    |> form("#suggested-form", use: ["track:#{madness.id}:title"])
    |> render_submit()

    assert has_element?(page, "#tag-preview", "The Madness and the Damage Done")
  end

  test "Keep mine on a Track", %{conn: conn, cd: cd, madness: madness} do
    {:ok, page, _html} = live(conn, ~p"/releases/#{cd.id}")
    row = "#suggested-track-#{madness.id}-title"
    page |> element("#{row} button", "Keep mine") |> render_click()
    refute has_element?(page, row)
  end
end
