defmodule Cantella.Acquisition.FailuresTest do
  # Writes settings or Storage Roots other tests also write: run alone, or the
  # unique indexes deadlock.
  use Cantella.DataCase, async: false
  use Oban.Testing, repo: Cantella.Repo

  import Cantella.AcquisitionFixtures

  alias Cantella.{Acquisition, Repo}
  alias Cantella.Acquisition.{Blocklist, Download, Failures, Rules, Spectrum, Wanted, Wanting}

  setup do
    stub_acquisition()
    editor = Cantella.AccountsFixtures.scope_fixture(:editor)

    artist =
      Repo.insert!(%Cantella.Catalogue.Artist{
        name: "Shining",
        name_key: "shining-#{System.unique_integer([:positive])}"
      })

    wanted =
      Repo.insert!(%Wanted{
        artist_id: artist.id,
        source: "discogs",
        item_type: "master",
        item_id: "227594",
        title: "Blackjazz",
        added_by_id: editor.user.id
      })

    %{editor: editor, artist: artist, wanted: wanted}
  end

  defp download(client, attrs) do
    Repo.insert!(
      struct(
        %Download{
          download_client_id: client.id,
          title: "Shining - Blackjazz [FLAC]",
          status: :downloading,
          progress: 0.5
        },
        attrs
      )
    )
  end

  # Records the requests a stub sees, then answers as `fun` does.
  defp record(fun) do
    test = self()

    stub_acquisition(fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      send(test, {:request, conn.host, conn.method, conn.request_path, conn.query_params, body})
      fun.(conn)
    end)
  end

  describe "blocking by hand" do
    test "an Editor blocks a Download without touching the Soulseek user", %{editor: editor} do
      download = %Download{
        protocol: "soulseek",
        guid: "slsk://someone/x",
        title: "Blackjazz [FLAC]",
        indexer: "Soulseek: someone"
      }

      assert {:ok, entry} = Blocklist.block(editor, download, "Wrong rip")
      assert entry.reason == "Wrong rip"
      assert entry.added_by_id == editor.user.id
      assert is_nil(entry.username)
      refute MapSet.member?(Blocklist.failed_users(), "someone")
    end

    test "blocking the same result twice keeps one entry", %{editor: editor} do
      result = %Cantella.Acquisition.Result{
        protocol: "torrent",
        info_hash: "abc123",
        title: "A thing",
        indexer: "X"
      }

      {:ok, _} = Blocklist.block(editor, result, "first")
      {:ok, _} = Blocklist.block(editor, result, "second")
      assert [%{reason: "second", key: "abc123"}] = Repo.all(Blocklist)
    end

    test "a viewer can't, and a result with nothing to know it by can't be", %{editor: editor} do
      viewer = Cantella.AccountsFixtures.scope_fixture(:viewer)
      result = %Cantella.Acquisition.Result{protocol: "usenet", title: "No id", indexer: "X"}

      assert {:error, :unauthorized} = Blocklist.block(viewer, result, "nope")
      assert {:error, :no_key} = Blocklist.block(editor, result, "nope")
      assert Repo.all(Blocklist) == []
    end

    test "which Downloads are blocked", %{editor: editor} do
      blocked = %Download{
        id: Ecto.UUID.generate(),
        protocol: "torrent",
        client_ref: "h1",
        title: "a"
      }

      free = %Download{
        id: Ecto.UUID.generate(),
        protocol: "torrent",
        client_ref: "h2",
        title: "b"
      }

      {:ok, _} = Blocklist.block(editor, blocked, "bad")

      assert Blocklist.blocked_downloads([blocked, free]) == MapSet.new([blocked.id])
    end
  end

  test "a stalled torrent fails: Blocklist, out of qBittorrent with its files, and searched for again",
       %{wanted: wanted} do
    qbit = qbittorrent_fixture()
    stale = DateTime.add(DateTime.utc_now(), -25 * 3600)

    stalled =
      download(qbit, %{
        client_ref: "aaa",
        protocol: "torrent",
        guid: "g",
        indexer: "Tracker",
        wanted_id: wanted.id,
        inserted_at: stale,
        progress_at: stale
      })

    record(fn
      %{host: "qbit", request_path: "/api/v2/torrents/info"} = conn ->
        Req.Test.json(conn, [%{"hash" => "aaa", "state" => "stalledDL", "progress" => 0.5}])

      _ ->
        nil
    end)

    :ok = Acquisition.refresh()

    assert %{status: :failed, error: "No progress for 24 hours", cleared_at: %DateTime{}} =
             Repo.reload!(stalled)

    assert [%Blocklist{key: "aaa", reason: "No progress for 24 hours", protocol: "torrent"}] =
             Repo.all(Blocklist)

    assert_received {:request, "qbit", "POST", "/api/v2/torrents/delete", _, body}
    assert URI.decode_query(body) == %{"hashes" => "aaa", "deleteFiles" => "true"}

    assert_enqueued(
      worker: Cantella.Acquisition.Worker,
      args: %{"task" => "search_wanted", "wanted_id" => wanted.id}
    )
  end

  test "a torrent making progress isn't stalled, nor is one with stalls switched off" do
    qbit = qbittorrent_fixture()
    stale = DateTime.add(DateTime.utc_now(), -25 * 3600)
    moving = download(qbit, %{client_ref: "aaa", protocol: "torrent", progress_at: stale})

    stub_acquisition(fn
      %{host: "qbit", request_path: "/api/v2/torrents/info"} = conn ->
        Req.Test.json(conn, [%{"hash" => "aaa", "state" => "downloading", "progress" => 0.6}])

      _ ->
        nil
    end)

    :ok = Acquisition.refresh()
    assert %{status: :downloading, progress: 0.6} = moving = Repo.reload!(moving)
    assert DateTime.diff(DateTime.utc_now(), moving.progress_at) < 60

    Cantella.Settings.put("torrent_stall_hours", 0)
    moving |> Ecto.Changeset.change(progress_at: stale, progress: 0.6) |> Repo.update!()
    :ok = Acquisition.refresh()
    assert Repo.reload!(moving).status == :downloading
  end

  test "SABnzbd's failure is the download's" do
    sab = sabnzbd_fixture()
    failed = download(sab, %{client_ref: "SABnzbd_nzo_1", protocol: "usenet", guid: "nzb-1"})

    record(fn
      %{host: "sab", query_params: %{"mode" => "history", "name" => "delete"}} = conn ->
        Req.Test.json(conn, %{"status" => true})

      %{host: "sab", query_params: %{"mode" => "history"}} = conn ->
        Req.Test.json(conn, %{
          "history" => %{
            "slots" => [
              %{
                "nzo_id" => "SABnzbd_nzo_1",
                "status" => "Failed",
                "fail_message" => "Out of retention"
              }
            ]
          }
        })

      _ ->
        nil
    end)

    :ok = Acquisition.refresh()
    assert %{status: :failed, error: "Out of retention"} = Repo.reload!(failed)
    assert [%Blocklist{key: "nzb-1"}] = Repo.all(Blocklist)

    assert_received {:request, "sab", "GET", "/api",
                     %{"name" => "delete", "value" => "SABnzbd_nzo_1", "del_files" => "1"}, _}
  end

  describe "Soulseek" do
    defp transfer(batch, name, state, attrs \\ %{}) do
      Map.merge(
        %{
          "id" => "t-#{name}",
          "batchId" => batch,
          "username" => "goodrips",
          "filename" => "Music\\Blackjazz\\#{name}",
          "size" => 10,
          "bytesTransferred" => 0,
          "state" => state
        },
        attrs
      )
    end

    defp transfers(list) do
      fn
        %{host: "slskd", method: "GET", request_path: "/api/v0/transfers/downloads"} = conn ->
          Req.Test.json(conn, [%{"username" => "goodrips", "directories" => [%{"files" => list}]}])

        _ ->
          nil
      end
    end

    test "a file that fails is asked for again, into the same folder, up to 3 times" do
      slskd = slskd_fixture()
      batch = Ecto.UUID.generate()

      soulseek =
        download(slskd, %{
          client_ref: batch,
          protocol: "soulseek",
          indexer: "Soulseek: goodrips",
          guid: "slsk://goodrips/Music\\Blackjazz"
        })

      record(
        transfers([
          transfer(batch, "01.flac", "Completed, Succeeded", %{"bytesTransferred" => 10}),
          transfer(batch, "02.flac", "Completed, Errored")
        ])
      )

      :ok = Acquisition.refresh()

      assert_received {:request, "slskd", "DELETE",
                       "/api/v0/transfers/downloads/goodrips/t-02.flac", %{"remove" => "true"}, _}

      assert_received {:request, "slskd", "POST", "/api/v0/transfers/downloads/batches", _, body}
      retry = Jason.decode!(body)
      assert retry["options"]["destination"] == "cantella/#{batch}"
      assert [%{"filename" => "Music\\Blackjazz\\02.flac"}] = retry["files"]

      soulseek = Repo.reload!(soulseek)
      assert soulseek.retries == 1
      assert soulseek.client_ref == "#{batch},#{retry["id"]}"
      assert soulseek.status == :downloading

      # The third retry fails too: given up on.
      soulseek |> Ecto.Changeset.change(retries: 3) |> Repo.update!()

      record(
        transfers([
          transfer(batch, "01.flac", "Completed, Succeeded", %{"bytesTransferred" => 10}),
          transfer(retry["id"], "02.flac", "Completed, TimedOut")
        ])
      )

      :ok = Acquisition.refresh()

      assert %{status: :failed, error: "1 files still failed after 3 retries"} =
               Repo.reload!(soulseek)

      assert [%Blocklist{username: "goodrips"}] = Repo.all(Blocklist)
      assert Blocklist.failed_users() == MapSet.new(["goodrips"])
    end

    test "a user who rejects it, or a queue that never moves, fails it straight away" do
      slskd = slskd_fixture()

      rejected =
        download(slskd, %{
          client_ref: "b1",
          protocol: "soulseek",
          indexer: "Soulseek: goodrips",
          guid: "slsk://a"
        })

      queued =
        download(slskd, %{
          client_ref: "b2",
          protocol: "soulseek",
          indexer: "Soulseek: goodrips",
          guid: "slsk://b",
          status: :queued,
          inserted_at: DateTime.add(DateTime.utc_now(), -7 * 3600)
        })

      stub_acquisition(
        transfers([
          transfer("b1", "01.flac", "Completed, Rejected"),
          transfer("b2", "01.flac", "Queued, Remotely")
        ])
      )

      :ok = Acquisition.refresh()
      assert %{status: :failed, error: "goodrips rejected it"} = Repo.reload!(rejected)

      assert %{status: :failed, error: "Still in goodrips's queue after 6 hours"} =
               Repo.reload!(queued)
    end
  end

  test "the Blocklist and users who failed are left out of automatic grabs, and marked in Manual search",
       %{editor: editor, wanted: wanted} do
    connect_prowlarr(Cantella.AccountsFixtures.scope_fixture(:admin))
    qbit = qbittorrent_fixture()
    slskd_fixture()
    {_bytes, hash} = torrent()

    # The CD rip with its log failed before.
    old = download(qbit, %{client_ref: hash, protocol: "torrent", guid: "x", status: :failed})
    Blocklist.add(old, "No progress for 24 hours")

    # So did goodrips on Soulseek.
    Blocklist.add(
      %Download{
        protocol: "soulseek",
        guid: "slsk://goodrips/old",
        title: "old",
        indexer: "Soulseek: goodrips"
      },
      "goodrips rejected it"
    )

    {:ok, %{results: results}} =
      Acquisition.search(editor, %{artist: "Shining", album: "Blackjazz"})

    judged =
      Rules.judge(results, Rules.profiles(nil), nil, [
        ["Fisheye", "The Madness and the Damage Done"]
      ])

    log_cue = Enum.find(judged, &(&1.result.info_hash == hash))

    assert {log_cue.ok, log_cue.reasons} ==
             {false, ["on the Blocklist: No progress for 24 hours"]}

    good = Enum.find(judged, &(&1.result.soulseek && &1.result.soulseek.username == "goodrips"))
    assert good.reasons == ["goodrips failed recently"]

    # Wanted grabs the 24-bit torrent, the best left.
    :ok = Wanting.search(Repo.reload!(wanted))
    assert Repo.get_by!(Download, wanted_id: wanted.id).title == "Shining - Blackjazz 24bit FLAC"
  end

  test "an ignored Import is given up on", %{editor: editor} do
    qbit = qbittorrent_fixture()

    waiting =
      download(qbit, %{client_ref: "ccc", protocol: "torrent", guid: "g", status: :waiting})

    {:ok, ignored} = Cantella.Acquisition.Import.ignore(editor, waiting)

    assert {ignored.status, ignored.error, ignored.decided_by_id} ==
             {:ignored, "Ignored by #{editor.user.username}", editor.user.id}

    assert [%Blocklist{key: "ccc", added_by_id: id}] = Repo.all(Blocklist)
    assert id == editor.user.id
  end

  test "a failure setting" do
    admin = Cantella.AccountsFixtures.scope_fixture(:admin)
    assert Failures.setting("soulseek_queue_hours") == 6
    :ok = Failures.set(admin, "soulseek_queue_hours", 12)
    assert Failures.setting("soulseek_queue_hours") == 12
    assert {:error, :invalid} = Failures.set(admin, "soulseek_queue_hours", -1)
  end

  @tag :tmp_dir
  test "fake lossless: a FLAC made from a 128 kbps MP3 is told from a real one", %{tmp_dir: dir} do
    real = Path.join(dir, "real.flac")
    mp3 = Path.join(dir, "lossy.mp3")
    fake = Path.join(dir, "fake.flac")
    run = &({_, 0} = System.cmd("ffmpeg", ~w(-v error -y) ++ &1, stderr_to_stdout: true))

    run.(~w(-f lavfi -i anoisesrc=d=8:c=pink:r=44100:a=0.3 -ac 2) ++ [real])
    run.(["-i", real, "-c:a", "libmp3lame", "-b:a", "128k", mp3])
    run.(["-i", mp3, fake])

    assert Spectrum.problem("ffmpeg", real) == nil
    assert Spectrum.problem("ffmpeg", fake) == "stops below 20 kHz, as MP3s at 128 kbps or so do"

    # Silence can't be told either way.
    silent = Path.join(dir, "silent.flac")
    run.(~w(-f lavfi -i anullsrc=r=44100:cl=stereo -t 2) ++ [silent])
    assert Spectrum.problem("ffmpeg", silent) == nil
  end
end
