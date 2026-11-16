defmodule SongOrbitWeb.MergedEditionsLiveTest do
  # Tokens and contacts are app-wide config, so these run apart from async tests.
  use SongOrbitWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import SongOrbit.AccountsFixtures
  import SongOrbit.AudioFixtures
  import SongOrbit.DiscogsFixtures
  import SongOrbit.MusicBrainzFixtures

  alias SongOrbit.{Library, Repo}
  alias SongOrbit.Catalogue.Artist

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

    for n <- [1, 2] do
      audio_file!(Path.join([dir, "cd", "#{n}.flac"]),
        tags: %{
          "artist" => "Shining",
          "album_artist" => "Shining",
          "album" => "Blackjazz",
          "date" => "2010",
          "DISCOGS" => "2131338",
          "MUSICBRAINZ_ALBUMID" => blackjazz_cd(),
          "MUSICBRAINZ_ALBUMARTISTID" => shining(),
          "title" => "T#{n}",
          "track" => "#{n}"
        },
        seconds: n / 10
      )
    end

    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)
    drain()
    %{artist: Repo.get_by!(Artist, name: "Shining")}
  end

  defp drain do
    for _ <- 1..3 do
      Oban.drain_queue(queue: :musicbrainz, with_safety: false, with_recursion: true)
      Oban.drain_queue(queue: :discogs, with_safety: false, with_recursion: true)
    end
  end

  setup :log_in_viewer

  test "a tracked album lists both lists' editions, and one can be skipped", %{
    conn: conn,
    artist: artist
  } do
    {:ok, page, _html} = live(conn, ~p"/artists/#{artist.id}")
    page |> element("#completionist-master-227594") |> render_change(%{"value" => "on"})
    drain()

    {:ok, page, _html} = live(conn, ~p"/artists/#{artist.id}")
    assert has_element?(page, "#edition-score-227594", "1 of 5 editions")
    assert has_element?(page, "#version-2131338[data-owned]")

    vinyl = "#version-mb-1cfdc58a-6ca9-4d41-953e-6aef88ff314a"
    assert has_element?(page, "#{vinyl}-only", "MusicBrainz only")
    assert has_element?(page, "#{vinyl} a[href^='https://musicbrainz.org/release/']")

    page |> element("#{vinyl} button", "Not interested") |> render_click()
    assert has_element?(page, "#edition-score-227594", "1 of 4 editions")
  end
end
