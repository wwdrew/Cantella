defmodule Cantella.AcquisitionTest do
  use Cantella.DataCase, async: true
  use Oban.Testing, repo: Cantella.Repo

  import Cantella.AcquisitionFixtures

  alias Cantella.Acquisition
  alias Cantella.Acquisition.{Download, Indexer}
  alias Cantella.AccountsFixtures

  setup do
    stub_acquisition()
    %{scope: AccountsFixtures.scope_fixture(:admin)}
  end

  describe "Prowlarr" do
    test "connecting reads its music and other indexers", %{scope: scope} do
      assert {:error, "Prowlarr refused the API key."} =
               Acquisition.set_prowlarr(scope, "http://prowlarr:9696", "wrong")

      assert Acquisition.prowlarr() == nil

      connect_prowlarr(scope)
      assert %{url: "http://prowlarr:9696"} = Acquisition.prowlarr()
      assert %{version: "1.28.2.4885", error: nil} = Acquisition.prowlarr_status()

      assert [usenet, films, tracker] = Acquisition.indexers()
      assert {usenet.name, usenet.music_search, Indexer.music?(usenet)} == {"Usenet", false, true}
      assert {tracker.music_search, tracker.categories} == {true, [3000, 3040]}
      refute Indexer.music?(films)

      # A blank key keeps the saved one.
      assert :ok = Acquisition.set_prowlarr(scope, "http://prowlarr:9696/", "")
    end

    test "connecting it, or adding a client, searches for what was Wanted before", %{scope: scope} do
      artist = Repo.insert!(%Cantella.Catalogue.Artist{name: "Overkill", name_key: "overkill"})

      wanted =
        Repo.insert!(%Cantella.Acquisition.Wanted{
          artist_id: artist.id,
          source: "discogs",
          item_type: "master",
          item_id: "106101",
          title: "Feel the Fire"
        })

      connect_prowlarr(scope)

      assert_enqueued(
        worker: Cantella.Acquisition.Worker,
        args: %{"task" => "search_wanted", "wanted_id" => wanted.id}
      )

      Repo.delete_all(Oban.Job)

      {:ok, _} =
        Acquisition.save_client(scope, %Cantella.Acquisition.DownloadClient{}, %{
          "kind" => "sabnzbd",
          "name" => "SAB",
          "url" => "http://sab:8085",
          "api_key" => "sab-key"
        })

      assert_enqueued(
        worker: Cantella.Acquisition.Worker,
        args: %{"task" => "search_wanted", "wanted_id" => wanted.id}
      )
    end

    test "only Admins connect it" do
      editor = AccountsFixtures.scope_fixture(:editor)

      assert {:error, :unauthorized} =
               Acquisition.set_prowlarr(editor, "http://prowlarr:9696", "k")
    end
  end

  describe "Download Clients" do
    test "a health check finds the folder through a Remote Path Mapping", %{scope: scope} do
      unmapped = Acquisition.check_client(qbittorrent_fixture())
      assert unmapped.version == "v5.0.2"
      assert [problem] = unmapped.problems
      assert problem =~ "downloads into /downloads, which Cantella can't see"

      mapped = Acquisition.check_client(qbittorrent_fixture(System.tmp_dir!()))
      assert mapped.problems == []

      {:ok, wrong} =
        Acquisition.save_client(scope, qbittorrent_fixture(), %{"password" => "nope"})

      assert wrong.problems == ["qBittorrent refused the username or password."]
    end

    @tag :tmp_dir
    test "SABnzbd without Cantella's category says so", %{tmp_dir: tmp_dir} do
      File.mkdir_p!(Path.join(tmp_dir, "complete"))
      client = Acquisition.check_client(sabnzbd_fixture(tmp_dir))
      assert [problem] = client.problems
      assert problem =~ "no “cantella” category"
    end

    test "saving keeps a password the form leaves blank", %{scope: scope} do
      client = qbittorrent_fixture(System.tmp_dir!())

      {:ok, saved} =
        Acquisition.save_client(scope, client, %{"name" => "Seedbox", "password" => ""})

      assert {saved.name, saved.password, saved.problems} == {"Seedbox", "secret", []}
    end
  end

  describe "searching" do
    setup %{scope: scope} do
      connect_prowlarr(scope)
      :ok
    end

    test "every music indexer, by artist and album where it can, best first", %{scope: scope} do
      {:ok, %{results: results, failed: []}} =
        Acquisition.search(scope, %{artist: "Shining", album: "Blackjazz"})

      assert Enum.map(results, &{&1.title, &1.indexer}) == [
               {"Shining - Blackjazz 24bit FLAC", "Tracker"},
               {"Shining - Blackjazz (2010) [FLAC] {INDIE045CD} log cue", "Tracker"},
               {"Shining-Blackjazz-FLAC-2010", "Usenet"},
               {"Shining - Blackjazz (2010) [MP3 320]", "Tracker"}
             ]
    end

    test "an indexer that fails is backed off, and said to have failed", %{scope: scope} do
      stub_acquisition(fn
        %{host: "prowlarr", request_path: "/2/api"} = conn ->
          Plug.Conn.send_resp(conn, 429, "")

        _ ->
          nil
      end)

      {:ok, %{failed: [{%{name: "Usenet"}, "is limiting how often it's searched"}]}} =
        Acquisition.search(scope, %{artist: "Shining", album: "Blackjazz"})

      usenet = Repo.get_by!(Indexer, name: "Usenet")
      assert usenet.failures == 1
      assert Indexer.backed_off?(usenet, DateTime.utc_now())

      # Not asked again while it's backed off.
      {:ok, %{failed: [], results: results}} =
        Acquisition.search(scope, %{artist: "Shining", album: "Blackjazz"})

      refute Enum.any?(results, &(&1.indexer == "Usenet"))
    end

    test "Viewers can't search" do
      viewer = AccountsFixtures.scope_fixture(:viewer)
      assert {:error, :unauthorized} = Acquisition.search(viewer, %{query: "x"})
    end
  end

  describe "grabbing" do
    setup %{scope: scope} do
      connect_prowlarr(scope)

      artist =
        Repo.insert!(%Cantella.Catalogue.Artist{
          name: "Shining",
          name_key: "shining-#{System.unique_integer([:positive])}"
        })

      {:ok, %{results: results}} =
        Acquisition.search(scope, %{artist: "Shining", album: "Blackjazz"})

      %{artist: artist, results: Map.new(results, &{&1.title, &1})}
    end

    test "a torrent is uploaded to qBittorrent and known by its hash", %{
      scope: scope,
      artist: artist,
      results: results
    } do
      qbit = qbittorrent_fixture()
      {_bytes, hash} = torrent()
      test = self()

      stub_acquisition(fn
        %{host: "qbit", request_path: "/api/v2/torrents/add"} = conn ->
          {:ok, body, _conn} = Plug.Conn.read_body(conn)
          send(test, {:added, body})
          nil

        _ ->
          nil
      end)

      target = %{
        artist_id: artist.id,
        target_source: "discogs",
        target_type: "master",
        target_id: "227594",
        target_title: "Blackjazz"
      }

      result = results["Shining - Blackjazz (2010) [FLAC] {INDIE045CD} log cue"]
      assert {:ok, download} = Acquisition.grab(scope, result, target)

      assert_received {:added, body}
      assert body =~ ~s(name="category"\r\n\r\ncantella)
      assert body =~ ~s(filename="#{hash}.torrent")

      assert download.client_ref == hash
      assert download.download_client_id == qbit.id

      assert {download.status, download.target_title, download.indexer} ==
               {:queued, "Blackjazz", "Tracker"}

      assert_enqueued(worker: Cantella.Acquisition.Worker, args: %{"task" => "refresh"})
    end

    test "a magnet link is passed on as it is", %{scope: scope, results: results} do
      qbittorrent_fixture()
      {:ok, download} = Acquisition.grab(scope, results["Shining - Blackjazz 24bit FLAC"])
      assert download.client_ref == String.duplicate("c", 40)
    end

    test "an NZB goes to SABnzbd", %{scope: scope, results: results} do
      sabnzbd_fixture()
      {:ok, download} = Acquisition.grab(scope, results["Shining-Blackjazz-FLAC-2010"])
      assert {download.client_ref, download.protocol} == {"SABnzbd_nzo_abc123", "usenet"}
    end

    test "grabbing a result that's already on its way doesn't send it again",
         %{scope: scope, results: results} do
      sabnzbd_fixture()
      result = results["Shining-Blackjazz-FLAC-2010"]
      test = self()

      stub_acquisition(fn
        %{host: "sab", query_params: %{"mode" => "addfile"}} ->
          send(test, :nzb_sent)
          nil

        _ ->
          nil
      end)

      {:ok, first} = Acquisition.grab(scope, result)
      {:ok, second} = Acquisition.grab(scope, result)

      assert second.id == first.id
      assert_received :nzb_sent
      refute_received :nzb_sent
    end

    test "a result that failed can be grabbed again", %{scope: scope, results: results} do
      sabnzbd_fixture()
      result = results["Shining-Blackjazz-FLAC-2010"]

      {:ok, first} = Acquisition.grab(scope, result)
      first |> Ecto.Changeset.change(status: :failed) |> Repo.update!()

      assert {:ok, again} = Acquisition.grab(scope, result)
      assert again.status == :queued
    end

    test "without a client for its protocol, nothing is sent", %{scope: scope, results: results} do
      sabnzbd_fixture()

      assert {:error, "There's no Download Client for torrents." <> _} =
               Acquisition.grab(scope, results["Shining - Blackjazz 24bit FLAC"])

      assert Repo.aggregate(Download, :count) == 0
    end
  end

  describe "watching" do
    test "progress, then finished with its files mapped, or gone", %{scope: scope} do
      qbit = qbittorrent_fixture("/mnt/downloads")
      sab = sabnzbd_fixture()

      insert = fn client, ref ->
        Repo.insert!(%Download{
          download_client_id: client.id,
          client_ref: ref,
          title: ref,
          protocol: "torrent",
          status: :queued,
          grabbed_by_id: scope.user.id
        })
      end

      downloading = insert.(qbit, "aaa")
      done = insert.(qbit, "bbb")
      # Listed before, so it's been taken out of qBittorrent; one just
      # added and not listed yet is left alone.
      gone =
        qbit
        |> insert.("ccc")
        |> Ecto.Changeset.change(client_status: "uploading")
        |> Repo.update!()

      new = insert.(qbit, "ddd")
      failed = insert.(sab, "SABnzbd_nzo_1")
      queued = insert.(sab, "SABnzbd_nzo_2")

      stub_acquisition(fn
        %{host: "qbit", request_path: "/api/v2/torrents/info"} = conn ->
          Req.Test.json(conn, [
            %{
              "hash" => "AAA",
              "state" => "downloading",
              "progress" => 0.5,
              "size" => 100,
              "amount_left" => 50,
              "eta" => 60,
              "content_path" => "/downloads/A"
            },
            %{
              "hash" => "bbb",
              "state" => "stalledUP",
              "progress" => 1,
              "size" => 100,
              "amount_left" => 0,
              "eta" => 8_640_000,
              "content_path" => "/downloads/Shining - Blackjazz"
            }
          ])

        %{host: "sab", query_params: %{"mode" => "queue"}} = conn ->
          Req.Test.json(conn, %{
            "queue" => %{
              "slots" => [
                %{
                  "nzo_id" => "SABnzbd_nzo_2",
                  "status" => "Downloading",
                  "percentage" => "25",
                  "mb" => "100",
                  "mbleft" => "75",
                  "timeleft" => "0:01:30"
                }
              ]
            }
          })

        %{host: "sab", query_params: %{"mode" => "history"}} = conn ->
          Req.Test.json(conn, %{
            "history" => %{
              "slots" => [
                %{
                  "nzo_id" => "SABnzbd_nzo_1",
                  "status" => "Failed",
                  "fail_message" => "Repair failed, not enough repair blocks"
                }
              ]
            }
          })

        _ ->
          nil
      end)

      assert Acquisition.watching?()
      :ok = Acquisition.refresh()

      assert %{status: :downloading, progress: 0.5, eta_seconds: 60} = Repo.reload!(downloading)

      assert %{
               status: :completed,
               local_path: "/mnt/downloads/Shining - Blackjazz",
               eta_seconds: nil
             } =
               done = Repo.reload!(done)

      assert done.completed_at

      assert %{status: :removed, error: "qBittorrent doesn't have it any more."} =
               Repo.reload!(gone)

      assert %{status: :queued} = Repo.reload!(new)

      assert %{status: :failed, error: "Repair failed" <> _} = Repo.reload!(failed)
      assert %{status: :downloading, progress: 0.25, eta_seconds: 90} = Repo.reload!(queued)

      assert %{completed: 1, failed: 1, downloading: 2, removed: 1, queued: 1} =
               Acquisition.counts()
    end
  end
end
