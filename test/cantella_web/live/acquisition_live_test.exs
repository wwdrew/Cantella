defmodule CantellaWeb.AcquisitionLiveTest do
  use CantellaWeb.ConnCase, async: true
  use Oban.Testing, repo: Cantella.Repo

  import Phoenix.LiveViewTest
  import Cantella.AcquisitionFixtures

  alias Cantella.Acquisition.{Download, DownloadClient}
  alias Cantella.Repo

  setup do
    stub_acquisition()
    :ok
  end

  describe "Settings → Acquisition" do
    setup :log_in_admin

    test "connecting Prowlarr lists its indexers and their health", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/settings/acquisition")
      assert has_element?(view, "#prowlarr-status[data-status=off]")

      view
      |> form("#prowlarr-form", prowlarr: %{url: "http://prowlarr:9696", api_key: "wrong"})
      |> render_submit()

      assert render(view) =~ "Prowlarr refused the API key."

      view
      |> form("#prowlarr-form", prowlarr: %{url: "http://prowlarr:9696", api_key: "prowlarr-key"})
      |> render_submit()

      assert has_element?(view, "#prowlarr-status[data-status=connected]", "1.28.2.4885")
      assert has_element?(view, "#indexer-1", "Artist and album")
      assert has_element?(view, "#indexer-2", "Words")
      assert has_element?(view, "#indexer-3 .indexer-health", "Lists no music")
      # The key is never shown back.
      refute render(view) =~ "prowlarr-key"
    end

    test "adding a Torznab indexer directly, without Prowlarr", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/settings/acquisition")
      view |> element("#indexer-new-torznab") |> render_click()

      attrs = %{name: "Tracker", url: "http://torznab", api_path: "/api", api_key: "wrong"}
      view |> form("#indexer-form", indexer: attrs) |> render_submit()
      assert render(view) =~ "Tracker Incorrect user credentials"

      view |> form("#indexer-form", indexer: %{attrs | api_key: "torznab-key"}) |> render_submit()
      assert render(view) =~ "Tracker is added."
      refute has_element?(view, "#indexer-form")
      assert has_element?(view, "#indexers tr", "Torznab")
      assert has_element?(view, "#indexers tr", "Artist and album")
      refute render(view) =~ "torznab-key"
    end

    @tag :tmp_dir
    test "adding qBittorrent with a Remote Path Mapping, checked as it's saved", %{
      conn: conn,
      tmp_dir: tmp_dir
    } do
      {:ok, view, _html} = live(conn, ~p"/settings/acquisition")

      view |> element("#client-new-qbittorrent") |> render_click()

      view
      |> form("#client-form")
      |> render_change(%{"download_client" => %{"mappings_sort" => ["new"]}})

      assert has_element?(
               view,
               "#client-form input[name='download_client[path_mappings][0][remote]']"
             )

      view
      |> form("#client-form",
        download_client: %{
          name: "qBittorrent",
          url: "http://qbit:8080/",
          username: "admin",
          password: "secret",
          path_mappings: %{"0" => %{remote: "/downloads", local: tmp_dir}}
        }
      )
      |> render_submit()

      client = Repo.one!(DownloadClient)
      assert client.url == "http://qbit:8080"
      assert [%{remote: "/downloads", local: ^tmp_dir}] = client.path_mappings
      assert has_element?(view, "#client-#{client.id}[data-healthy]", "Connected, version v5.0.2")
      refute render(view) =~ "secret"
    end

    test "a client Cantella can't see the folder of says how to fix it", %{conn: conn} do
      client = qbittorrent_fixture()
      {:ok, view, _html} = live(conn, ~p"/settings/acquisition")

      view |> element("#client-check-#{client.id}") |> render_click()
      render_async(view)

      assert has_element?(
               view,
               "#client-#{client.id} .client-problem",
               "add a Remote Path Mapping"
             )
    end

    test "Edit opens in the row of the client it's on", %{conn: conn} do
      sab = sabnzbd_fixture()
      qbit = qbittorrent_fixture()
      {:ok, view, _html} = live(conn, ~p"/settings/acquisition")

      view |> element("#client-edit-#{qbit.id}") |> render_click()
      assert has_element?(view, "#client-#{qbit.id} #client-form h3", "Edit qBittorrent")
      refute has_element?(view, "#client-#{sab.id} #client-form")
      assert has_element?(view, "#client-form input[name='download_client[username]']")
      refute has_element?(view, "#client-form input[name='download_client[api_key]']")
    end

    test "Editors can't open it", %{conn: conn} do
      editor = Cantella.AccountsFixtures.user_fixture(:editor)
      conn = log_in_user(conn, editor)
      assert {:error, {:redirect, _}} = live(conn, ~p"/settings/acquisition")
    end
  end

  describe "Manual search, the Queue and the Overview" do
    setup :log_in_editor

    setup %{scope: _} do
      admin = Cantella.AccountsFixtures.scope_fixture(:admin)
      connect_prowlarr(admin)
      qbittorrent_fixture(System.tmp_dir!())

      artist =
        Repo.insert!(%Cantella.Catalogue.Artist{
          name: "Shining",
          name_key: "shining-#{System.unique_integer([:positive])}"
        })

      %{artist: artist}
    end

    test "search for an album, grab a result, and see it in the Queue", %{
      conn: conn,
      artist: artist
    } do
      params = %{
        artist: artist.id,
        source: "discogs",
        type: "master",
        id: "227594",
        title: "Blackjazz"
      }

      {:ok, view, _html} = live(conn, ~p"/downloads/search?#{params}")
      render_async(view)

      # Each source says what it found, once it has.
      assert has_element?(view, "#search-sources li[data-status=done]", "results")

      assert has_element?(view, "#result-0", "Shining - Blackjazz 24bit FLAC")
      assert has_element?(view, "#result-0", "FLAC 24-bit")
      assert has_element?(view, "#result-1", "Log")
      assert has_element?(view, "#result-2[data-protocol=usenet]")

      view |> element("#grab-1") |> render_click()
      render_async(view)
      assert has_element?(view, "#result-1", "Sent")

      download = Repo.one!(Download)
      assert {download.artist_id, download.target_id} == {artist.id, "227594"}

      {:ok, queue, _html} = live(conn, ~p"/downloads")
      assert has_element?(queue, "#download-#{download.id}[data-status=queued]", "Blackjazz")
      assert has_element?(queue, "#download-#{download.id}", "for")

      {:ok, overview, _html} = live(conn, ~p"/")
      render_async(overview, 5_000)
      assert has_element?(overview, "#downloads-downloading", "1")
    end

    test "a result can be blocked before it's grabbed, and stays blocked", %{
      conn: conn,
      artist: artist
    } do
      {:ok, view, _html} =
        live(conn, ~p"/downloads/search?#{%{artist: artist.id, title: "Blackjazz"}}")

      render_async(view)

      view |> element("#block-1") |> render_click()
      assert has_element?(view, "#blocked-1", "Blocked")
      refute has_element?(view, "#grab-1")
      refute has_element?(view, "#block-1")

      assert [%{reason: "Blocked by hand in Manual search", title: title}] =
               Repo.all(Cantella.Acquisition.Blocklist)

      assert title =~ "Blackjazz"

      # The next search names it as on the Blocklist (and lists it last).
      {:ok, again, _html} =
        live(conn, ~p"/downloads/search?#{%{artist: artist.id, title: "Blackjazz"}}")

      render_async(again)
      assert has_element?(again, ".result-rejected", "on the Blocklist: Blocked by hand")
    end

    test "with no SABnzbd, a Usenet result can't be grabbed, and says why", %{
      conn: conn,
      artist: artist
    } do
      {:ok, view, _html} =
        live(conn, ~p"/downloads/search?#{%{artist: artist.id, title: "Blackjazz"}}")

      render_async(view)

      view |> element("#result-2[data-protocol=usenet] #grab-2") |> render_click()
      render_async(view)

      assert render(view) =~ "no Download Client for Usenet"
    end
  end

  describe "Manual Import and History (#120)" do
    setup :log_in_editor

    setup %{user: user} do
      download =
        Repo.insert!(%Download{
          client_ref: "bbb",
          title: "Shining - Blackjazz (2010) [FLAC]",
          protocol: "torrent",
          status: :waiting,
          grabbed_by_id: user.id,
          local_path: "/downloads/Shining - Blackjazz",
          problems: ["It has 2 audio files; this edition has 3 tracks."],
          files: [
            %{
              "path" => "/downloads/Shining - Blackjazz/01 Fisheye.flac",
              "duration_ms" => 1000,
              "recording_id" => "r1"
            },
            %{
              "path" => "/downloads/Shining - Blackjazz/02 Madness.flac",
              "duration_ms" => 1000,
              "recording_id" => nil
            }
          ],
          match: %{
            "release_id" => "11111111-2222-3333-4444-555555555555",
            "title" => "Blackjazz",
            "artist" => "Shining",
            "summary" => "2010-01-18 · CD · Indie Recordings INDIE045CD · NO",
            "values" => %{},
            "tracks" => [
              %{
                "disc" => 1,
                "number" => 1,
                "title" => "Fisheye",
                "length_ms" => 1000,
                "file" => 0
              },
              %{
                "disc" => 1,
                "number" => 2,
                "title" => "The Madness",
                "length_ms" => 1000,
                "file" => 1
              },
              %{
                "disc" => 1,
                "number" => 3,
                "title" => "Exit Sun",
                "length_ms" => 1000,
                "file" => nil
              }
            ]
          }
        })

      %{download: download}
    end

    test "a waiting Download shows its files beside the edition, and can be ignored", %{
      conn: conn,
      download: download
    } do
      {:ok, overview, _html} = live(conn, ~p"/")
      render_async(overview, 5_000)
      assert has_element?(overview, "#attention-downloads", "Downloads waiting for you")

      {:ok, queue, _html} = live(conn, ~p"/downloads")

      assert has_element?(
               queue,
               "#download-#{download.id}[data-status=waiting]",
               "Choose what to do"
             )

      {:ok, view, _html} = live(conn, ~p"/downloads/#{download.id}")
      assert has_element?(view, "#download-problems", "this edition has 3 tracks")
      assert has_element?(view, "#file-0", "by its sound")
      assert has_element?(view, "#file-1", "Not by its sound")
      assert has_element?(view, "#download-files", "Exit Sun")
      assert has_element?(view, "#import-accept", "Import as Blackjazz")

      view |> element("#import-ignore") |> render_click()
      render_async(view)
      assert has_element?(view, "#download-status[data-status=ignored]")

      {:ok, history, _html} = live(conn, ~p"/downloads?tab=history")
      assert has_element?(history, "#download-#{download.id}[data-status=ignored]")
    end

    test "checking again against a release needs a MusicBrainz address", %{
      conn: conn,
      download: download
    } do
      {:ok, view, _html} = live(conn, ~p"/downloads/#{download.id}")
      view |> form("#import-recheck", %{release: "not an id"}) |> render_submit()
      render_async(view)
      assert render(view) =~ "Give a MusicBrainz release"
    end

    test "Check again is a job, and one stuck Checking can be checked again", %{
      conn: conn,
      download: download
    } do
      {:ok, view, _html} = live(conn, ~p"/downloads/#{download.id}")
      view |> form("#import-recheck", %{release: ""}) |> render_submit()
      render_async(view)
      assert has_element?(view, "#download-status[data-status=checking]")
      refute has_element?(view, "#manual-import")

      assert_enqueued(
        worker: Cantella.Acquisition.Worker,
        args: %{"task" => "import", "download_id" => download.id}
      )

      view |> element("#check-again-stuck") |> render_click()
      render_async(view)
      assert render(view) =~ "Checking it again."
    end

    test "Viewers see it but can't choose", %{conn: conn, download: download} do
      viewer = Cantella.AccountsFixtures.user_fixture(:viewer)
      {:ok, view, _html} = live(log_in_user(conn, viewer), ~p"/downloads/#{download.id}")
      assert has_element?(view, "#download-problems")
      refute has_element?(view, "#manual-import")
    end
  end

  describe "Download Rules (#121)" do
    setup :log_in_admin

    test "a new Quality Profile, and using it for the library", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/settings/download-rules")
      assert has_element?(view, "#profiles-quality", "Lossless")
      assert has_element?(view, "#profiles-release", "prefers log (10), cue (5)")

      view |> element("#new-quality") |> render_click()

      view
      |> form("#profile-form-quality",
        profile: %{name: "Portable", qualities: ["mp3_v0", "mp3_320"], cutoff: "mp3_v0"}
      )
      |> render_submit()

      profile = Repo.get_by!(Cantella.Acquisition.QualityProfile, name: "Portable")
      assert has_element?(view, "#profile-#{profile.id}", "MP3 320, MP3 V0 · cutoff MP3 V0")

      view |> element("#profile-#{profile.id} button", "Use for the library") |> render_click()
      assert Cantella.Acquisition.Rules.profiles(nil).quality.id == profile.id

      # A profile deleted elsewhere is told, not a crash.
      gone = %{"kind" => "quality", "id" => Ecto.UUID.generate()}
      assert render_hook(view, "edit", gone) =~ "already gone"
      assert render_hook(view, "delete", gone) =~ "already gone"
    end
  end

  describe "Soulseek (#131)" do
    setup :log_in_admin

    test "adding slskd, and its results in Manual search", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/settings/acquisition")
      view |> element("#client-new-slskd") |> render_click()

      view
      |> form("#client-form",
        download_client: %{name: "slskd", url: "http://slskd:5030", api_key: "slskd-key"}
      )
      |> render_submit()

      client = Repo.get_by!(DownloadClient, kind: "slskd")
      assert client.version == "0.22.5"
      assert has_element?(view, "#client-#{client.id} .client-problem", "/slskd/downloads")
      assert has_element?(view, "#soulseek-automatic")

      artist =
        Repo.insert!(%Cantella.Catalogue.Artist{
          name: "Shining",
          name_key: "shining-#{System.unique_integer([:positive])}"
        })

      {:ok, search, _html} =
        live(conn, ~p"/downloads/search?#{%{artist: artist.id, title: "Blackjazz"}}")

      render_async(search)

      assert has_element?(search, "tr[data-protocol=soulseek] .soulseek-user", "goodrips")
      assert has_element?(search, "tr[data-protocol=soulseek]", "Free slot")

      assert has_element?(
               search,
               "tr[data-protocol=soulseek] .soulseek-files",
               "with Blackjazz.log"
             )

      # Without MusicBrainz or Discogs, its tracklist can't be checked.
      assert has_element?(
               search,
               "tr[data-protocol=soulseek] .result-rejected",
               "tracklist couldn't be checked"
             )
    end

    test "the Preferred source", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/settings/download-rules")
      view |> form("#preferred-source-form", %{source: "torrent"}) |> render_change()
      assert Cantella.Acquisition.Rules.preferred_source() == "torrent"
    end
  end

  describe "failures and the Blocklist (#123, #134)" do
    setup :log_in_admin

    test "the Blocklist, and taking an entry off", %{conn: conn} do
      entry =
        Cantella.Acquisition.Blocklist.add(
          %Download{
            protocol: "soulseek",
            guid: "slsk://goodrips/x",
            title: "Blackjazz [FLAC]",
            indexer: "Soulseek: goodrips"
          },
          "goodrips rejected it"
        )

      {:ok, view, _html} = live(conn, ~p"/downloads?tab=blocklist")
      assert has_element?(view, "#blocked-#{entry.id}", "goodrips rejected it")

      view |> element("#blocked-#{entry.id} button", "Take off") |> render_click()
      assert has_element?(view, "#blocklist-empty")
    end

    test "an imported Download can be blocked from History, and taken off again", %{conn: conn} do
      download =
        Repo.insert!(%Download{
          client_ref: "ccc",
          guid: "guid-ccc",
          title: "Shining - Blackjazz [MP3]",
          protocol: "torrent",
          indexer: "Somewhere",
          status: :imported
        })

      {:ok, view, _html} = live(conn, ~p"/downloads?tab=history")
      view |> element("#block-#{download.id}") |> render_click()

      assert has_element?(view, "#blocked-mark-#{download.id}", "won't be grabbed again")
      refute has_element?(view, "#block-#{download.id}")
      # Nothing about the Download itself changed.
      assert Repo.reload!(download).status == :imported

      {:ok, list, _html} = live(conn, ~p"/downloads?tab=blocklist")
      assert has_element?(list, "#blocklist", "Shining - Blackjazz [MP3]")
      assert has_element?(list, "#blocklist", "Blocked by hand after it was grabbed")

      [entry] = Repo.all(Cantella.Acquisition.Blocklist)
      list |> element("#blocked-#{entry.id} button", "Take off") |> render_click()

      {:ok, history, _html} = live(conn, ~p"/downloads?tab=history")
      assert has_element?(history, "#block-#{download.id}")
    end

    test "the failure settings", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/settings/acquisition")
      assert has_element?(view, "#failures-torrent_stall_hours[value='24']")

      view
      |> form("#failures-form", %{
        "torrent_stall_hours" => "48",
        "soulseek_queue_hours" => "6",
        "soulseek_idle_hours" => "1",
        "soulseek_user_days" => "3"
      })
      |> render_submit()

      assert Cantella.Acquisition.Failures.setting("torrent_stall_hours") == 48
      assert Cantella.Acquisition.Blocklist.user_days() == 3
    end
  end

  describe "lossless and lossy libraries (#132)" do
    setup :log_in_admin

    @tag :tmp_dir
    test "what each Storage Root holds, and the library for each kind", %{
      conn: conn,
      tmp_dir: dir
    } do
      for name <- ~w(masters phone), do: File.mkdir_p!(Path.join(dir, name))

      masters =
        Repo.insert!(%Cantella.Library.StorageRoot{
          name: "Masters",
          path: Path.join(dir, "masters")
        })

      phone =
        Repo.insert!(%Cantella.Library.StorageRoot{name: "Phone", path: Path.join(dir, "phone")})

      {:ok, roots, _html} = live(conn, ~p"/settings/storage-roots")

      roots
      |> form("#holds-#{phone.id}", %{"root_id" => phone.id, "root" => %{"holds" => "lossy"}})
      |> render_change()

      assert Repo.reload!(phone).holds == "lossy"

      {:ok, view, _html} = live(conn, ~p"/settings/acquisition")
      # Phone holds only lossy audio, so it isn't offered for lossless.
      refute has_element?(view, "#import-lossless option[value='#{phone.id}']")
      assert has_element?(view, "#import-lossy option[value='#{phone.id}']")

      view
      |> form("#import-lossy-form", %{"kind" => "lossy", "root" => phone.id})
      |> render_change()

      assert Cantella.Acquisition.Import.root("lossy").id == phone.id
      assert Cantella.Acquisition.Import.root("lossless").id == masters.id
    end
  end
end
