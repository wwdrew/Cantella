defmodule CantellaWeb.Catalogue.BrowseTest do
  # Writes settings or Storage Roots other tests also write: run alone, or the
  # unique indexes deadlock.
  use CantellaWeb.ConnCase, async: false

  import Ecto.Query
  import Phoenix.LiveViewTest

  alias Cantella.{Catalogue, Repo}
  alias Cantella.Catalogue.{Artist, Release, Track}
  alias Cantella.Library.{AudioFile, StorageRoot}

  setup :log_in_viewer

  setup do
    root =
      Repo.insert!(%StorageRoot{
        name: "Music #{System.unique_integer([:positive])}",
        path: "/music/#{System.unique_integer([:positive])}"
      })

    file = fn path, format, tags ->
      Repo.insert!(%AudioFile{
        storage_root_id: root.id,
        relative_path: path,
        format: format,
        size: 1,
        mtime: DateTime.utc_now(:second),
        last_seen_at: DateTime.utc_now(),
        inspected_at: DateTime.utc_now(:second),
        duration_ms: 185_000,
        tags: Map.new(tags, fn {k, v} -> {k, [v]} end)
      })
    end

    low = %{"ARTIST" => "David Bowie", "ALBUM" => "Low", "DATE" => "1977"}

    file.(
      "Low/01.flac",
      :flac,
      Map.merge(low, %{"TRACKNUMBER" => "1", "TITLE" => "Speed of Life"})
    )

    file.(
      "Low/02.flac",
      :flac,
      Map.merge(low, %{"TRACKNUMBER" => "2", "TITLE" => "Breaking Glass"})
    )

    file.(
      "mp3/Low/02.mp3",
      :mp3,
      Map.merge(low, %{"TRACKNUMBER" => "2", "TITLE" => "Breaking Glass"})
    )

    spawn = %{"ALBUM" => "Spawn The Album", "COMPILATION" => "1", "DATE" => "1997"}

    file.(
      "Spawn/01.flac",
      :flac,
      Map.merge(spawn, %{
        "ARTIST" => "Filter & The Crystal Method",
        "TRACKNUMBER" => "1",
        "TITLE" => "(Can't You) Trip Like I Do"
      })
    )

    file.(
      "Spawn/02.flac",
      :flac,
      Map.merge(spawn, %{
        "ARTIST" => "David Bowie",
        "TRACKNUMBER" => "2",
        "TITLE" => "I'm Afraid of Americans"
      })
    )

    :ok = Catalogue.perform_cataloguing(root.id)
    %{low: Repo.get_by!(Release, title: "Low"), bowie: Repo.get_by!(Artist, name: "David Bowie")}
  end

  test "Releases are a grid of covers", %{conn: conn, low: low} do
    {:ok, view, _html} = live(conn, ~p"/releases")
    assert has_element?(view, ~s(#releases a[href="/releases/#{low.id}"]), "Low")
    assert has_element?(view, "#releases", "Various Artists")
    assert has_element?(view, ~s(#nav-releases[aria-current="page"]))
  end

  test "every Release cover carries a badge per file type", %{conn: conn, low: low, bowie: bowie} do
    card = ~s(#releases a[href="/releases/#{low.id}"])

    {:ok, view, _html} = live(conn, ~p"/releases")
    assert has_element?(view, ~s(#{card} .file-types li[data-format="flac"]), "FLAC")
    assert has_element?(view, ~s(#{card} .file-types li[data-format="mp3"]), "MP3")

    # Best first: the first badge sits furthest right.
    assert view |> element(card) |> render() =~ ~r/FLAC.*MP3/s

    {:ok, view, _html} = live(conn, ~p"/releases/#{low.id}")
    assert has_element?(view, ~s(.file-types li[data-format="mp3"]))

    {:ok, view, _html} = live(conn, ~p"/artists/#{bowie.id}")
    assert has_element?(view, ~s(#artist-releases .file-types li[data-format="flac"]))

    {:ok, view, _html} = live(conn, ~p"/search?q=low")
    assert has_element?(view, ~s(#release-results .file-types li[data-format="mp3"]))

    {:ok, view, _html} = live(conn, ~p"/")
    render_async(view, 5_000)
    assert has_element?(view, ~s(#recently-added .file-types li[data-format="flac"]))
  end

  test "a Release lists its tracks, with a Copy in another format", %{conn: conn, low: low} do
    {:ok, view, _html} = live(conn, ~p"/releases/#{low.id}")
    assert has_element?(view, "h1", "Low")
    assert has_element?(view, "#release-artist", "David Bowie")
    assert has_element?(view, "#release-tab-tracks")
    assert has_element?(view, "#release-panel-tracks")
    assert has_element?(view, "#release-tab-files")

    [_one, two] =
      Repo.all(from t in Track, where: t.release_id == ^low.id, order_by: t.track_number)

    # FLAC and MP3 of the same track are Copies: shown, not flagged.
    refute has_element?(view, "#track-#{two.id}", "Duplicate")
    assert view |> element("#track-#{two.id}") |> render() =~ ~r/FLAC.*MP3/s
    assert has_element?(view, "#track-#{two.id}", "3:05")

    # Incomplete MP3 copy surfaces as a chip that opens Files.
    assert has_element?(view, ~s(#chip-copies[href="/releases/#{low.id}?tab=files"]))
    view |> element("#release-tab-files") |> render_click()
    assert_patch(view, ~p"/releases/#{low.id}?tab=files")
    assert has_element?(view, ~s(#copies [data-format="flac"]), "2 of 2 tracks")
    assert has_element?(view, ~s(#copies [data-format="mp3"]), "1 of 2 tracks")
    assert has_element?(view, ~s(#copies [data-format="mp3"]), "mp3/Low")
  end

  test "the same track twice in the same format is a Duplicate", %{conn: conn, low: low} do
    [one, _two] =
      Repo.all(from t in Track, where: t.release_id == ^low.id, order_by: t.track_number)

    [file] = Repo.all(from f in AudioFile, where: f.track_id == ^one.id)

    Repo.insert!(%{
      file
      | id: nil,
        relative_path: "Low (copy)/01.flac",
        file_hash: nil,
        audio_hash: nil
    })

    {:ok, view, _html} = live(conn, ~p"/releases/#{low.id}")
    assert has_element?(view, "#track-#{one.id}", "Duplicate")

    {:ok, view, _html} = live(conn, ~p"/")
    render_async(view, 5_000)
    assert has_element?(view, "#attention-duplicates", "2")
    refute has_element?(view, "#attention-duplicates", "mp3")
  end

  test "an Artist shows their Releases and what else they appear on", %{conn: conn, bowie: bowie} do
    {:ok, view, _html} = live(conn, ~p"/artists/#{bowie.id}")
    assert has_element?(view, "#artist-releases", "Low")
    assert has_element?(view, "#appears-on", "Spawn The Album")
    assert has_element?(view, "#appears-on", "I'm Afraid of Americans")
    refute has_element?(view, "#appears-on", "(Can't You) Trip Like I Do")

    # The grid shows the count as a badge on the portrait; the list says it in words.
    {:ok, grid, _html} = live(conn, ~p"/artists")
    refute has_element?(grid, ~s(#artists a[href="/artists/#{bowie.id}"]), "1 album")

    {:ok, view, _html} = live(conn, ~p"/artists?view=list")
    assert has_element?(view, ~s(#artists a[href="/artists/#{bowie.id}"]), "1 album")
  end

  test "search finds artists, releases and tracks, even misspelt", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/search?q=bowei")
    assert has_element?(view, "#artist-results", "David Bowie")

    view |> form("#search-form", q: "glass") |> render_change()
    assert has_element?(view, "#track-results", "Breaking Glass")

    view |> form("#search-form", q: "spawn") |> render_change()
    assert has_element?(view, "#release-results", "Spawn The Album")

    view |> form("#search-form", q: "zzzzqq") |> render_change()
    assert has_element?(view, "#no-results")
  end

  test "unknown ids go back to the list", %{conn: conn} do
    assert {:error, {:live_redirect, %{to: "/releases"}}} =
             live(conn, ~p"/releases/#{Ecto.UUID.generate()}")

    assert {:error, {:live_redirect, %{to: "/artists"}}} = live(conn, ~p"/artists/nope")
  end

  test "artwork is served only for stored hashes", %{conn: conn} do
    hash = Cantella.Catalogue.Artwork.store(File.read!(cover!()))
    conn = get(conn, ~p"/artwork/#{hash}")
    assert response(conn, 200)
    assert get_resp_header(conn, "content-type") == ["image/jpeg"]

    assert response(get(build_conn(), ~p"/artwork/#{hash}"), 302)
    assert response(get(conn, "/artwork/..%2F..%2Fetc%2Fpasswd"), 404)
  end

  defp cover! do
    path =
      Path.join(System.tmp_dir!(), "cantella-cover-#{System.unique_integer([:positive])}.png")

    {_, 0} =
      System.cmd(
        "ffmpeg",
        ~w(-nostdin -v error -y -f lavfi -i color=c=red:s=32x32 -frames:v 1) ++ [path],
        stderr_to_stdout: true
      )

    on_exit(fn -> File.rm(path) end)
    path
  end

  describe "Albums" do
    defp titles(view) do
      view
      |> element("#releases")
      |> render()
      |> then(&Regex.scan(~r/(Low|Spawn The Album)/, &1, capture: :first))
      |> List.flatten()
      |> Enum.uniq()
    end

    test "searches by title or artist, as you type", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/releases")
      assert titles(view) == ["Low", "Spawn The Album"]

      view |> form("#albums-search", %{q: "spawn"}) |> render_change()
      assert_patch(view, ~p"/releases?q=spawn")
      assert titles(view) == ["Spawn The Album"]

      view |> form("#albums-search", %{q: "bowie"}) |> render_change()
      assert titles(view) == ["Low"]

      view |> form("#albums-search", %{q: "nothing like it"}) |> render_change()
      assert has_element?(view, "#albums-none")
    end

    test "narrows by format family, with each chip's count", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/releases")
      assert has_element?(view, "#albums-family-lossless", "2")
      assert has_element?(view, "#albums-family-lossy", "1")
      refute has_element?(view, "#albums-family-hires")

      view |> element("#albums-family-lossy") |> render_click()
      assert_patch(view, ~p"/releases?family=lossy")
      assert titles(view) == ["Low"]
      assert has_element?(view, ~s(#albums-family-lossy[aria-pressed="true"][title*="show all"]))
      assert has_element?(view, ~s(#albums-family-lossless.opacity-40))

      # Clicking it again shows them all.
      view |> element("#albums-family-lossy") |> render_click()
      assert_patch(view, ~p"/releases")
      assert titles(view) == ["Low", "Spawn The Album"]
    end

    test "each cover marks the catalogues it's linked to", %{conn: conn, low: low} do
      Repo.insert!(%Cantella.ExternalLink{
        subject_type: "release",
        subject_id: low.id,
        source: "discogs",
        external_id: "1",
        status: :linked,
        origin: :confirmed
      })

      {:ok, view, _html} = live(conn, ~p"/releases")
      card = ~s(#releases a[href="/releases/#{low.id}"])
      assert has_element?(view, ~s(#{card} .source-marks li[data-source="discogs"]))
      refute has_element?(view, ~s(#{card} .source-marks li[data-source="musicbrainz"]))
      refute has_element?(view, ".source-marks li[data-source='musicbrainz']")

      # The list keeps each source's place, marked or not.
      {:ok, view, _html} = live(conn, ~p"/releases?view=list")
      assert has_element?(view, ~s(ul#releases .source-marks li[data-source="discogs"]))
      assert has_element?(view, ~s(ul#releases .source-marks li.invisible[aria-hidden="true"]))
    end

    test "sorts by title either way, and shows a list", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/releases?sort=title&dir=desc")
      assert titles(view) == ["Spawn The Album", "Low"]

      {:ok, view, _html} = live(conn, ~p"/releases?view=list")
      assert has_element?(view, "ul#releases li", "Low")
    end

    test "the A–Z rail jumps to a letter", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/releases?sort=title")
      assert has_element?(view, "#albums-rail button", "L")
      assert has_element?(view, "#albums-rail button", "S")
      assert has_element?(view, "#letter-S", "Spawn The Album")

      view |> element("#albums-rail button", "S") |> render_click()
      assert_push_event(view, "scroll-to", %{id: "letter-S"})
    end

    test "more load as you scroll", %{conn: conn} do
      scope = Cantella.Accounts.Scope.for_user(Cantella.AccountsFixtures.user_fixture())
      {:ok, %{entries: [_one], total: 2}} = Catalogue.browse_albums(scope, limit: 1)
      {:ok, 1} = Catalogue.albums_before(scope, [sort: :title], "S")
      {:ok, 1} = Catalogue.albums_before(scope, [sort: :title, dir: :desc], "L")

      {:ok, view, _html} = live(conn, ~p"/releases")
      refute has_element?(view, "#albums-more")
    end

    test "a Discography-only Release Group with nothing held stays off Albums", %{
      conn: conn,
      bowie: bowie
    } do
      # Listed from Discogs/MusicBrainz but no Releases in the library.
      Repo.insert!(%Cantella.Catalogue.ReleaseGroup{
        title: "Unheld Only",
        artist_id: bowie.id,
        year: 1999,
        kind: :album,
        listed: true,
        first_seen_at: DateTime.utc_now()
      })

      scope = Cantella.Accounts.Scope.for_user(Cantella.AccountsFixtures.user_fixture())
      {:ok, %{entries: entries, total: 2}} = Catalogue.browse_albums(scope, sort: :title)
      refute Enum.any?(entries, &(&1.group.title == "Unheld Only"))

      {:ok, view, _html} = live(conn, ~p"/releases?sort=title")
      refute has_element?(view, "#releases", "Unheld Only")
    end
  end

  describe "Artists" do
    test "search, filter chips, sort, and letter sections with the rail", %{
      conn: conn,
      bowie: bowie
    } do
      {:ok, view, _html} = live(conn, ~p"/artists")
      assert has_element?(view, "#letter-D", "David Bowie")
      assert has_element?(view, "#artists-rail button", "D")
      assert has_element?(view, "#artist-#{bowie.id}", "DB")

      view |> form("#artists-search", %{q: "bowie"}) |> render_change()
      assert_patch(view, ~p"/artists?q=bowie")
      assert has_element?(view, "#artist-#{bowie.id}")
      refute has_element?(view, "#artists", "Filter & The Crystal Method")

      {:ok, view, _html} = live(conn, ~p"/artists")
      refute has_element?(view, "#artists-filter-many")

      # Nothing here is linked to Discogs or MusicBrainz.
      view |> element("#artists-filter-unlinked") |> render_click()
      assert_patch(view, ~p"/artists?filter=unlinked")
      assert has_element?(view, "#artist-#{bowie.id}")
      assert has_element?(view, ~s(#artists-filter-unlinked[aria-pressed="true"]))

      view |> element("#artists-filter-unlinked") |> render_click()
      assert_patch(view, ~p"/artists")

      {:ok, view, _html} = live(conn, ~p"/artists?filter=recent&sort=albums")
      assert has_element?(view, "#artist-#{bowie.id}")
      # Sorted by albums, there are no letter sections.
      refute has_element?(view, "#letter-D")
    end

    test "an Artist's page has a hero and tabs", %{conn: conn, bowie: bowie} do
      {:ok, view, _html} = live(conn, ~p"/artists/#{bowie.id}")
      assert has_element?(view, "#artist-hero h1", "David Bowie")
      assert has_element?(view, "#artist-tab-albums.tab-active")
      assert has_element?(view, "#artist-albums #artist-releases", "Low")
      assert has_element?(view, "#artist-sources.hidden")

      view |> element("#artist-tab-sources") |> render_click()
      assert_patch(view, ~p"/artists/#{bowie.id}?tab=sources")
      assert has_element?(view, "#artist-tab-sources.tab-active")
      assert has_element?(view, "#artist-albums.hidden")
      assert has_element?(view, "#artist-sources-empty")
    end
  end
end
