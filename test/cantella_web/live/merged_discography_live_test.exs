defmodule CantellaWeb.MergedDiscographyLiveTest do
  # Tokens and contacts are app-wide config, so these run apart from async tests.
  use CantellaWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures
  import Cantella.DiscogsFixtures
  import Cantella.MusicBrainzFixtures

  alias Cantella.{Library, Repo}
  alias Cantella.Catalogue.Artist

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
      audio_file!(Path.join([dir, "blackjazz", "#{n}.flac"]),
        tags: %{
          "artist" => "Shining",
          "album_artist" => "Shining",
          "album" => "Blackjazz",
          "date" => "2010",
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

    for _ <- 1..3 do
      Oban.drain_queue(queue: :musicbrainz, with_safety: false, with_recursion: true)
      Oban.drain_queue(queue: :discogs, with_safety: false, with_recursion: true)
    end

    %{artist: Repo.get_by!(Artist, name: "Shining")}
  end

  setup :log_in_viewer

  test "the checklist names both lists and marks what only one has", %{conn: conn, artist: artist} do
    {:ok, page, _html} = live(conn, ~p"/artists/#{artist.id}")
    assert has_element?(page, "#discography-sources", "Discogs and MusicBrainz")
    assert has_element?(page, "#item-master-227594[data-owned]")

    ragged = "#item-release-group-6c0c2f6a-0000-4000-8000-000000002001"
    assert has_element?(page, "#{ragged}[data-missing]")
    assert has_element?(page, "#{ragged}-only", "MusicBrainz only")
    # Its cover opens its page here, not MusicBrainz.
    assert has_element?(
             page,
             "#{ragged} a[href='/artists/#{artist.id}/albums/release-group/6c0c2f6a-0000-4000-8000-000000002001']"
           )

    refute has_element?(page, "#{ragged} a[href^='https://']")
    assert has_element?(page, "[id$='-only']", "Discogs only")
  end

  test "a Discography album opens its own page, with links out only as links", %{
    conn: conn,
    artist: artist
  } do
    mbid = "6c0c2f6a-0000-4000-8000-000000002001"
    {:ok, page, _html} = live(conn, ~p"/artists/#{artist.id}/albums/release-group/#{mbid}")

    assert has_element?(page, "#album-hero h1")
    assert has_element?(page, "#album-missing", "Not in your library")

    # Linked to MusicBrainz: its icon, in colour with a tick, opens it there.
    assert has_element?(
             page,
             ~s(#source-musicbrainz[data-linked][href="https://musicbrainz.org/release-group/#{mbid}"])
           )

    refute has_element?(page, "#source-discogs[data-linked]")

    # One in the library opens on its Release.
    blackjazz = Repo.get_by!(Cantella.Catalogue.Release, title: "Blackjazz")

    assert {:error, {:live_redirect, %{to: to}}} =
             live(conn, ~p"/artists/#{artist.id}/albums/master/227594")

    assert to == ~p"/releases/#{blackjazz.id}"
  end
end
