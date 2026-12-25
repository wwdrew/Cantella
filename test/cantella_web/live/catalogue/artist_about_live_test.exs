defmodule CantellaWeb.Catalogue.ArtistAboutLiveTest do
  use CantellaWeb.ConnCase, async: false
  use Oban.Testing, repo: Cantella.Repo

  import Phoenix.LiveViewTest

  alias Cantella.Repo
  alias Cantella.ArtistProfiles.Profile
  alias Cantella.Catalogue.{Artist, Release}

  setup do
    artist = Repo.insert!(%Artist{name: "Shining", sort_name: "Shining", name_key: "shining"})

    Repo.insert!(%Release{
      artist_id: artist.id,
      title: "Blackjazz",
      year: 2010,
      grouping_key: "bj"
    })

    %{artist: artist}
  end

  defp profile!(artist, attrs) do
    Repo.insert!(
      struct(
        Profile,
        Map.merge(
          %{artist_id: artist.id, checked_at: DateTime.utc_now(:second), facts: %{}},
          attrs
        )
      )
    )
  end

  describe "as an Editor" do
    setup :log_in_editor

    test "the artist page shows the summary, facts and the photo's credit", %{
      conn: conn,
      artist: artist
    } do
      profile!(artist, %{
        summary: "A Norwegian avant-garde metal band.",
        summary_url: "https://en.wikipedia.org/wiki/Shining_(Norwegian_band)",
        facts: %{
          "type" => "Group",
          "country" => "Norway",
          "begin" => "2000",
          "genres" => ["metal"]
        },
        photo_hash: String.duplicate("a", 64),
        photo_source: "Wikimedia Commons",
        photo_credit: "Jane Photographer",
        photo_license: "CC BY-SA 2.0"
      })

      {:ok, page, _html} = live(conn, ~p"/artists/#{artist.id}")

      assert has_element?(page, "#artist-summary", "A Norwegian avant-garde metal band.")
      assert has_element?(page, "#artist-facts", "Group · Norway · since 2000 · metal")
      assert has_element?(page, "#artist-photo-credit", "Jane Photographer")
      assert has_element?(page, "#artist-photo-credit", "CC BY-SA 2.0")
      assert has_element?(page, "#artist-hero img[src$='#{String.duplicate("a", 64)}']")
    end

    test "the photo can be removed, replaced from an address, or picked from candidates", %{
      conn: conn,
      artist: artist
    } do
      profile!(artist, %{photo_hash: String.duplicate("a", 64), photo_source: "Deezer"})

      Req.Test.stub(Cantella.Deezer.Client, fn conn ->
        Req.Test.json(conn, %{
          "data" => [
            %{
              "name" => "Shining",
              "picture_xl" => "https://cdn.example.com/s.jpg",
              "picture_medium" => "https://cdn.example.com/s-m.jpg"
            }
          ]
        })
      end)

      Req.Test.stub(Cantella.Artwork.Client, fn conn ->
        Req.Test.json(conn, %{"query" => %{"pages" => %{}}})
      end)

      {:ok, page, _html} = live(conn, ~p"/artists/#{artist.id}")
      refute has_element?(page, "#photo-panel")

      page |> element("#change-photo") |> render_click()
      assert has_element?(page, "#photo-panel")
      assert has_element?(page, "#remove-photo")
      assert render_async(page) =~ "Shining"
      assert has_element?(page, "#photo-candidate-0", "Deezer")

      page |> element("#remove-photo") |> render_click()
      refute has_element?(page, "#photo-panel")
      assert %{photo_hash: nil, photo_by_hand: true} = Cantella.ArtistProfiles.get(artist.id)

      page |> element("#change-photo") |> render_click()
      page |> form("#photo-url-form", url: "nonsense") |> render_submit()
      assert has_element?(page, "#photo-error", "isn't a picture")
    end

    @tag :tmp_dir
    test "a picture can be uploaded as the photo", %{conn: conn, artist: artist, tmp_dir: dir} do
      Req.Test.stub(Cantella.Deezer.Client, &Req.Test.json(&1, %{"data" => []}))
      Req.Test.stub(Cantella.Artwork.Client, &Req.Test.json(&1, %{"query" => %{}}))
      jpg = File.read!(Cantella.AudioFixtures.image!(Path.join(dir, "me.jpg"), "testsrc", 400))

      {:ok, page, _html} = live(conn, ~p"/artists/#{artist.id}")
      page |> element("#change-photo") |> render_click()

      upload = file_input(page, "#photo-upload-form", :photo, [%{name: "me.jpg", content: jpg}])
      render_upload(upload, "me.jpg")
      page |> form("#photo-upload-form") |> render_submit()

      assert %{photo_source: "Added by you", photo_by_hand: true} =
               Cantella.ArtistProfiles.get(artist.id)
    end

    test "a name MusicBrainz lists as another name for an artist opens that artist's page", %{
      conn: conn,
      artist: artist
    } do
      profile!(artist, %{facts: %{"aliases" => ["Pacifier"]}})
      other = Repo.insert!(%Artist{name: "Pacifier", sort_name: "Pacifier", name_key: "pacifier"})

      {:error, {:live_redirect, %{to: to}}} = live(conn, ~p"/artists/#{other.id}")
      assert to == "/artists/#{artist.id}"

      {:ok, page, _html} = live(conn, to)
      assert has_element?(page, "#artist-aliases", "Also known as")
      assert has_element?(page, "#artist-aliases", "Pacifier")
    end

    test "the Artists list says a bare other name is another name for the main artist", %{
      conn: conn,
      artist: artist
    } do
      profile!(artist, %{facts: %{"aliases" => ["Pacifier"]}})

      pacifier =
        Repo.insert!(%Artist{name: "Pacifier", sort_name: "Pacifier", name_key: "pacifier"})

      nobody = Repo.insert!(%Artist{name: "Nobody", sort_name: "Nobody", name_key: "nobody"})
      release = Repo.get_by!(Release, artist_id: artist.id)

      for {who, n} <- [{pacifier, 1}, {nobody, 2}] do
        recording =
          Repo.insert!(%Cantella.Catalogue.Recording{title: "Song #{n}", artist_id: who.id})

        Repo.insert!(%Cantella.Catalogue.Track{
          release_id: release.id,
          recording_id: recording.id,
          artist_id: who.id,
          title: "Song #{n}",
          track_number: n,
          position_key: "1-#{n}"
        })
      end

      {:ok, _page, html} = live(conn, ~p"/artists")

      assert html =~ "Another name for Shining"
      assert html =~ "On other artists&#39; albums"
      refute html =~ "On compilations"
    end

    test "another artist can be merged in from the artist page", %{conn: conn, artist: artist} do
      other =
        Repo.insert!(%Artist{name: "The Shining", sort_name: "Shining", name_key: "the shining"})

      Repo.insert!(%Release{artist_id: other.id, title: "Extra", year: 2001, grouping_key: "x"})

      {:ok, page, _html} = live(conn, ~p"/artists/#{artist.id}")
      page |> element("#open-merge") |> render_click()
      page |> form("#merge-form", %{name: "the shining"}) |> render_submit()

      assert has_element?(page, "#merge-confirm", "The Shining")
      assert has_element?(page, "#merge-confirm", "1 album")

      page |> element("#do-merge") |> render_click()
      assert_redirect(page, ~p"/artists/#{artist.id}")

      assert Repo.get(Artist, other.id) == nil
      assert Repo.get_by(Release, title: "Extra").artist_id == artist.id
    end

    test "a name nobody has says so", %{conn: conn, artist: artist} do
      {:ok, page, _html} = live(conn, ~p"/artists/#{artist.id}")
      page |> element("#open-merge") |> render_click()
      page |> form("#merge-form", %{name: "Nobody"}) |> render_submit()

      assert has_element?(page, "#merge-error", "No other artist")
      refute has_element?(page, "#do-merge")
    end

    test "albums credited under another name are listed under their own heading", %{
      conn: conn,
      artist: artist
    } do
      root = Repo.insert!(%Cantella.Library.StorageRoot{name: "Music", path: "/music"})
      own = Repo.get_by!(Release, artist_id: artist.id)

      other =
        Repo.insert!(%Release{
          artist_id: artist.id,
          title: "Odd",
          year: 2003,
          grouping_key: "odd"
        })

      for {release, album_artist, n} <- [{own, "Shining", 1}, {other, "Pacifier", 2}] do
        recording =
          Repo.insert!(%Cantella.Catalogue.Recording{title: "S#{n}", artist_id: artist.id})

        track =
          Repo.insert!(%Cantella.Catalogue.Track{
            release_id: release.id,
            recording_id: recording.id,
            title: "S#{n}",
            track_number: 1,
            position_key: "1-1"
          })

        Repo.insert!(%Cantella.Library.AudioFile{
          storage_root_id: root.id,
          relative_path: "f#{n}.flac",
          format: :flac,
          size: 1,
          mtime: ~U[2026-01-01 00:00:00Z],
          last_seen_at: DateTime.utc_now(),
          track_id: track.id,
          tags: %{"ALBUMARTIST" => [album_artist]}
        })
      end

      {:ok, page, _html} = live(conn, ~p"/artists/#{artist.id}")

      assert has_element?(page, "#credited-as-own", "As Shining")
      assert has_element?(page, "#credited-as-pacifier h2", "As Pacifier")
      assert has_element?(page, "#credited-as-pacifier", "Odd")
      refute has_element?(page, "#credited-as-pacifier", "Blackjazz")
    end

    test "an edition whose tracks name a known other name is listed under it, and counted", %{
      conn: conn,
      artist: artist
    } do
      profile!(artist, %{facts: %{"aliases" => ["Pacifier"]}})
      root = Repo.insert!(%Cantella.Library.StorageRoot{name: "Music", path: "/music"})
      release = Repo.get_by!(Release, artist_id: artist.id)
      bare = Repo.insert!(%Artist{name: "Pacifier", sort_name: "Pacifier", name_key: "pacifier"})
      recording = Repo.insert!(%Cantella.Catalogue.Recording{title: "S", artist_id: bare.id})

      track =
        Repo.insert!(%Cantella.Catalogue.Track{
          release_id: release.id,
          recording_id: recording.id,
          artist_id: bare.id,
          title: "S",
          track_number: 1,
          position_key: "1-1"
        })

      Repo.insert!(%Cantella.Library.AudioFile{
        storage_root_id: root.id,
        relative_path: "p.flac",
        format: :flac,
        size: 1,
        mtime: ~U[2026-01-01 00:00:00Z],
        last_seen_at: DateTime.utc_now(),
        track_id: track.id,
        tags: %{"ALBUMARTIST" => ["Shining"], "ARTIST" => ["Pacifier"]}
      })

      {:ok, page, _html} = live(conn, ~p"/artists/#{artist.id}")
      assert has_element?(page, "#credited-as-pacifier", "Blackjazz")

      {:ok, _list, html} = live(conn, ~p"/artists")
      assert html =~ "1 album"
      assert html =~ "Another name for Shining"
    end

    test "an artist credited under one name has no headings", %{conn: conn, artist: artist} do
      {:ok, page, _html} = live(conn, ~p"/artists/#{artist.id}")
      refute has_element?(page, "#credited-as-own")
    end

    test "a namesake with albums of its own keeps its page", %{conn: conn, artist: artist} do
      profile!(artist, %{facts: %{"aliases" => ["Pacifier"]}})
      other = Repo.insert!(%Artist{name: "Pacifier", sort_name: "Pacifier", name_key: "pacifier"})
      Repo.insert!(%Release{artist_id: other.id, title: "Own", year: 2000, grouping_key: "own"})

      {:ok, page, _html} = live(conn, ~p"/artists/#{other.id}")
      assert has_element?(page, "#artist-hero h1", "Pacifier")
    end

    test "an artist listed under an old name leads with the name now used", %{
      conn: conn,
      artist: artist
    } do
      profile!(artist, %{
        facts: %{"now" => "Hannah Lou Clark", "aliases" => ["Shining", "Hannah Clark"]}
      })

      {:ok, page, _html} = live(conn, ~p"/artists/#{artist.id}")

      assert has_element?(page, "#artist-hero h1", "Hannah Lou Clark")
      refute has_element?(page, "#artist-hero h1", "Shining")
      assert has_element?(page, "#artist-aliases", "Also known as")
      assert has_element?(page, "#artist-aliases", "Shining, Hannah Clark")
      # Their albums are still there, and the Artists list keeps the tagged name.
      assert has_element?(page, "a", "Blackjazz")
      assert page_title(page) =~ "Hannah Lou Clark"

      {:ok, list, _html} = live(conn, ~p"/artists")
      assert has_element?(list, "#artist-#{artist.id}", "Shining")
      refute has_element?(list, "#artist-#{artist.id}", "Hannah Lou Clark")
    end

    test "with nothing found yet, an Editor can ask for a look-up", %{conn: conn, artist: artist} do
      {:ok, page, _html} = live(conn, ~p"/artists/#{artist.id}")
      refute has_element?(page, "#artist-summary")
      assert has_element?(page, "#refresh-profile", "Look up a photo and summary")

      page |> element("#refresh-profile") |> render_click()
      assert_enqueued(worker: Cantella.ArtistProfiles.Worker, args: %{"artist_id" => artist.id})
    end

    test "the Artists page shows the photo in place of the cover", %{conn: conn, artist: artist} do
      Repo.update_all(Release, set: [artwork_hash: String.duplicate("c", 64)])
      profile!(artist, %{photo_hash: String.duplicate("b", 64), photo_source: "Deezer"})

      {:ok, page, _html} = live(conn, ~p"/artists")

      assert has_element?(page, "#artist-#{artist.id} img[src$='#{String.duplicate("b", 64)}']")
      refute has_element?(page, "#artist-#{artist.id} img[src$='#{String.duplicate("c", 64)}']")
    end
  end

  describe "as a Viewer" do
    setup :log_in_viewer

    test "a Viewer sees nothing to ask for when nothing was found", %{conn: conn, artist: artist} do
      {:ok, page, _html} = live(conn, ~p"/artists/#{artist.id}")
      refute has_element?(page, "#artist-about")
      refute has_element?(page, "#refresh-profile")
    end
  end
end
