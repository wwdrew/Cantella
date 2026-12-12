defmodule CantellaWeb.SuggestedValuesSourcesLiveTest do
  # Tokens and contacts are app-wide config, so these run apart from async tests.
  use CantellaWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures
  import Cantella.DiscogsFixtures
  import Cantella.MusicBrainzFixtures

  alias Cantella.{Library, Repo}
  alias Cantella.Catalogue.Release

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    connect_discogs()
    stub_discogs()
    connect_musicbrainz()

    # MusicBrainz names the CD's label differently from Discogs.
    stub_musicbrainz(fn conn ->
      if conn.request_path == "/ws/2/release/#{blackjazz_cd()}" do
        Req.Test.json(conn, %{
          "id" => blackjazz_cd(),
          "title" => "Blackjazz",
          "release-group" => %{"id" => "cd5183e5-d9b2-44f2-8a66-63a20c08614c"},
          "label-info" => [
            %{"catalog-number" => "INDIE045CD", "label" => %{"name" => "Indie Recordings Norway"}}
          ],
          "media" => [%{"format" => "CD"}]
        })
      else
        Cantella.MusicBrainzFixtures.answer(conn)
      end
    end)

    admin = scope_fixture(:admin)

    {:ok, root} =
      Library.create_storage_root(admin, %{
        name: "Music #{System.unique_integer([:positive])}",
        path: dir
      })

    for n <- [1, 2] do
      audio_file!(Path.join([dir, "blackjazz-cd", "#{n}.flac"]),
        tags: %{
          "artist" => "Shining",
          "album_artist" => "Shining",
          "album" => "Blackjazz",
          "date" => "2010",
          "DISCOGS" => "2131338",
          "MUSICBRAINZ_ALBUMID" => blackjazz_cd(),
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
    Oban.drain_queue(queue: :discogs, with_safety: false, with_recursion: true)
    Oban.drain_queue(queue: :musicbrainz, with_safety: false, with_recursion: true)

    %{cd: Repo.get_by!(Release, title: "Blackjazz")}
  end

  setup :log_in_editor

  test "the Main source's value is suggested, and what the other says is listed", %{
    conn: conn,
    cd: cd
  } do
    {:ok, page, _html} = live(conn, ~p"/releases/#{cd.id}")

    assert has_element?(page, "#suggested-label", "Indie Recordings Norway")
    assert has_element?(page, "#suggested-label", "from MusicBrainz")
    refute has_element?(page, "#suggested-label[data-kind=conflict]")

    assert has_element?(page, "#sources-differ-label", "Indie Recordings Norway")
    assert has_element?(page, "#sources-differ-label [data-other=discogs]", "Indie Recordings")

    assert has_element?(page, "#suggested-barcode", "from Discogs")
    assert has_element?(page, "#suggested-media", "from MusicBrainz and Discogs")

    page
    |> form("#suggested-form", use: ["label", "media"])
    |> render_submit()

    assert has_element?(page, "#tag-preview", "Indie Recordings Norway")
    assert has_element?(page, "#tag-preview", "CD")
  end

  test "a locked field is shown as your value, over what each source says", %{
    conn: conn,
    cd: cd
  } do
    editor = scope_fixture(:editor)
    :ok = Cantella.Tagging.Locks.lock(editor, cd.id, :label)
    {:ok, page, _html} = live(conn, ~p"/releases/#{cd.id}")

    assert has_element?(page, "#sources-differ-label [data-yours]", "your value")

    assert has_element?(
             page,
             "#sources-differ-label [data-other=musicbrainz]",
             "Indie Recordings Norway"
           )

    assert has_element?(page, "#sources-differ-label [data-other=discogs]", "Indie Recordings")
    refute has_element?(page, "#suggested-label")
  end
end
