defmodule Cantella.Acquisition.SoulseekTest do
  use Cantella.DataCase, async: false
  use Oban.Testing, repo: Cantella.Repo

  import Cantella.AcquisitionFixtures

  alias Cantella.{Acquisition, Repo}
  alias Cantella.Acquisition.{Download, Rules, Soulseek, Tracklists, Wanted, Wanting}
  alias Cantella.Acquisition.Clients.Slskd

  @group "cd5183e5-d9b2-44f2-8a66-63a20c08614c"

  describe "a user's answer" do
    test "is one result per album folder, audio only, with its quality from the files" do
      [good, slow, _partial] = Enum.flat_map(soulseek_responses(), &Soulseek.results/1)

      assert good.title == "Shining / 2010 - Blackjazz [FLAC]"
      assert good.protocol == "soulseek"
      assert good.size == 70_000_000
      assert %{format: :flac, bits: 16, log: true, cue: false} = good.quality
      assert Cantella.Acquisition.Quality.label(good.quality) == "FLAC"
      assert good.soulseek.username == "goodrips"
      assert good.soulseek.others == ["Blackjazz.log"]

      assert Enum.map(good.soulseek.files, & &1.name) == [
               "01 Fisheye.flac",
               "02 The Madness and the Damage Done.flac"
             ]

      assert Cantella.Acquisition.Quality.label(slow.quality) == "MP3 320"
      assert {slow.soulseek.free_slot, slow.soulseek.queue} == {false, 12}
    end

    test "discs in their own folders stay one album; 24-bit and ALAC are told apart" do
      file = fn path, attrs -> Map.merge(%{"filename" => path, "size" => 1}, attrs) end

      [result] =
        Soulseek.results(%{
          "username" => "u",
          "files" => [
            file.("A\\Album\\CD1\\01 One.flac", %{"extension" => "flac", "bitDepth" => 24}),
            file.("A\\Album\\CD2\\01 Two.flac", %{"extension" => "flac", "bitDepth" => 24})
          ]
        })

      assert result.title == "A / Album"
      assert length(result.soulseek.files) == 2
      assert Cantella.Acquisition.Quality.label(result.quality) == "FLAC 24-bit"

      [alac] =
        Soulseek.results(%{
          "username" => "u",
          "files" => [file.("B\\x.m4a", %{"extension" => "m4a", "bitDepth" => 16})]
        })

      assert alac.quality.format == :alac

      # Formats Cantella can't manage aren't offered.
      assert Soulseek.results(%{
               "username" => "u",
               "files" => [file.("C\\x.ape", %{"extension" => "ape"})]
             }) == []
    end
  end

  test "a folder whose files don't say their bit rate still gets a quality" do
    file = fn name ->
      %{"filename" => "A\\Album\\#{name}.mp3", "size" => 1, "extension" => "mp3"}
    end

    assert [result] =
             Soulseek.results(%{"username" => "u", "files" => [file.("01"), file.("02")]})

    assert result.quality.format == :mp3
    assert result.quality.bitrate == nil
  end

  test "the tracklist check" do
    [good, slow, partial] = Enum.flat_map(soulseek_responses(), &Soulseek.results/1)
    tracklists = [["Fisheye", "The Madness and the Damage Done"]]

    assert Tracklists.problem(good.soulseek, tracklists) == nil
    assert Tracklists.problem(slow.soulseek, tracklists) == nil
    assert Tracklists.problem(partial.soulseek, tracklists) == "1 files; the edition has 2 tracks"

    assert Tracklists.problem(good.soulseek, [["Fisheye", "Exit Sun"]]) ==
             "no file is named like “Exit Sun”"

    assert Tracklists.problem(good.soulseek, []) == "its tracklist couldn't be checked"
  end

  test "slskd's transfer states, folded into a Download" do
    file = fn state, done ->
      %{
        "state" => state,
        "size" => 100,
        "bytesTransferred" => done,
        "username" => "goodrips",
        "averageSpeed" => 10.0
      }
    end

    assert %{status: :completed, path: "/d/b", progress: 1.0} =
             Slskd.item(
               "b",
               [file.("Completed, Succeeded", 100), file.("Completed, Succeeded", 100)],
               "/d/b"
             )

    assert %{status: :downloading, progress: 0.75, eta_seconds: 5} =
             Slskd.item(
               "b",
               [file.("Completed, Succeeded", 100), file.("InProgress", 50)],
               "/d/b"
             )

    assert %{status: :queued, path: nil, client_status: "Queued, Remotely"} =
             Slskd.item("b", [file.("Queued, Remotely", 0), file.("Queued, Remotely", 0)], "/d/b")

    assert %{status: :failed, error: "1 of 2 files failed: Completed, Rejected"} =
             Slskd.item(
               "b",
               [file.("Completed, Succeeded", 100), file.("Completed, Rejected", 0)],
               "/d/b"
             )

    # As numbers: Completed | Succeeded, Queued | Remotely.
    assert Slskd.state(48) == :succeeded
    assert Slskd.state(4098) == :queued
    assert Slskd.state(272) == :failed
  end

  describe "with slskd connected" do
    setup do
      stub_acquisition()
      admin = Cantella.AccountsFixtures.scope_fixture(:admin)
      editor = Cantella.AccountsFixtures.scope_fixture(:editor)
      connect_prowlarr(admin)
      qbittorrent_fixture()
      slskd = slskd_fixture()
      artist = Repo.insert!(%Cantella.Catalogue.Artist{name: "Shining", name_key: "shining"})
      %{admin: admin, editor: editor, slskd: slskd, artist: artist}
    end

    test "its health check", %{slskd: slskd} do
      checked = Acquisition.check_client(slskd)
      assert checked.version == "0.22.5"
      assert [problem] = checked.problems
      assert problem =~ "downloads into /slskd/downloads, which Cantella can't see"
    end

    test "every search asks Soulseek too, ranked with everything else", %{editor: editor} do
      {:ok, %{results: results, failed: []}} =
        Acquisition.search(editor, %{artist: "Shining", album: "Blackjazz"})

      assert Enum.count(results, &(&1.protocol == "soulseek")) == 3

      judged =
        Rules.judge(results, Rules.profiles(nil), nil, [
          ["Fisheye", "The Madness and the Damage Done"]
        ])

      # Lossless only: the 24-bit torrent, the torrent with a log and cue
      # (+15), Soulseek's FLAC with its log file (+10), then Usenet's.
      assert judged |> Enum.filter(& &1.ok) |> Enum.map(&{&1.result.protocol, &1.score}) == [
               {"torrent", 0},
               {"torrent", 15},
               {"soulseek", 10},
               {"usenet", 0}
             ]

      partial =
        Enum.find(judged, &(&1.result.soulseek && &1.result.soulseek.username == "partial"))

      assert partial.reasons == ["1 files; the edition has 2 tracks"]
    end

    test "between equals, the Preferred source comes first, then a free slot" do
      [good, _slow, _] = Enum.flat_map(soulseek_responses(), &Soulseek.results/1)

      torrent = %Cantella.Acquisition.Result{
        title: "Blackjazz FLAC log",
        protocol: "torrent",
        seeders: 500,
        quality: Cantella.Acquisition.Quality.parse("FLAC log")
      }

      queued = %{good | soulseek: %{good.soulseek | free_slot: false, queue: 30}}
      profiles = Rules.profiles(nil)

      assert [%{result: %{protocol: "soulseek"}}, %{result: %{protocol: "torrent"}}] =
               Rules.judge([torrent, good], profiles)

      Cantella.Settings.put("preferred_source", "torrent")
      assert [%{result: %{protocol: "torrent"}}, _] = Rules.judge([good, torrent], profiles)
      Cantella.Settings.put("preferred_source", nil)

      # A free slot before a queue, when nothing else tells them apart.
      assert [%{result: ^good}, %{result: ^queued}] = Rules.judge([queued, good], profiles)
    end

    test "a folder grabbed is asked for as one batch, then watched and found", %{
      editor: editor,
      slskd: slskd
    } do
      test = self()

      stub_acquisition(fn
        %{host: "slskd", method: "POST", request_path: "/api/v0/transfers/downloads/batches"} =
            conn ->
          {:ok, body, _conn} = Plug.Conn.read_body(conn)
          send(test, {:batch, Jason.decode!(body)})
          nil

        _ ->
          nil
      end)

      {:ok, %{results: results}} =
        Acquisition.search(editor, %{artist: "Shining", album: "Blackjazz"})

      good = Enum.find(results, &(&1.soulseek && &1.soulseek.username == "goodrips"))
      {:ok, download} = Acquisition.grab(editor, good)

      assert_received {:batch, batch}
      assert batch["username"] == "goodrips"
      assert batch["id"] == download.client_ref
      assert batch["options"]["destination"] == "cantella/#{download.client_ref}"
      assert Enum.map(batch["files"], & &1["size"]) == [30_000_000, 40_000_000]

      assert {download.protocol, download.indexer, download.download_client_id} ==
               {"soulseek", "Soulseek: goodrips", slskd.id}

      transfer = fn name ->
        %{
          "id" => Ecto.UUID.generate(),
          "batchId" => download.client_ref,
          "username" => "goodrips",
          "filename" => "Music\\Shining\\2010 - Blackjazz [FLAC]\\#{name}",
          "size" => 10,
          "bytesTransferred" => 10,
          "state" => "Completed, Succeeded"
        }
      end

      stub_acquisition(fn
        %{host: "slskd", method: "GET", request_path: "/api/v0/transfers/downloads"} = conn ->
          Req.Test.json(conn, [
            %{
              "username" => "goodrips",
              "directories" => [
                %{"files" => [transfer.("01 Fisheye.flac"), transfer.("02 x.flac")]}
              ]
            }
          ])

        _ ->
          nil
      end)

      slskd
      |> Ecto.Changeset.change(
        path_mappings: [%{remote: "/slskd/downloads", local: "/mnt/slskd"}]
      )
      |> Repo.update!()

      :ok = Acquisition.refresh()

      assert %{status: :completed, local_path: local} = Repo.reload!(download)
      assert local == "/mnt/slskd/cantella/#{download.client_ref}"

      assert_enqueued(
        worker: Cantella.Acquisition.Worker,
        args: %{"task" => "import", "download_id" => download.id}
      )
    end

    test "a Wanted album is grabbed from Soulseek only if it's the tracklist", %{
      editor: editor,
      artist: artist
    } do
      Cantella.MusicBrainzFixtures.connect_musicbrainz()

      Req.Test.stub(Cantella.MusicBrainz.Client, fn conn ->
        Req.Test.json(conn, %{
          "releases" => [
            %{
              "media" => [
                %{
                  "tracks" => [
                    %{"title" => "Fisheye"},
                    %{"title" => "The Madness and the Damage Done"}
                  ]
                }
              ]
            }
          ]
        })
      end)

      # CD-quality FLAC only, no preferred words: the FLACs are equal, so
      # Soulseek's, the preferred source, wins; the folder with one track
      # (a free slot, and faster) fails the tracklist check.
      admin = Cantella.AccountsFixtures.scope_fixture(:admin)

      {:ok, only_flac} =
        Rules.save(admin, Rules.new(:quality), %{
          "name" => "CD",
          "qualities" => ["flac"],
          "cutoff" => "flac"
        })

      {:ok, plain} = Rules.save(admin, Rules.new(:release), %{"name" => "Plain"})

      :ok =
        Wanting.set_artist(editor, artist.id, %{
          "quality_profile_id" => only_flac.id,
          "release_profile_id" => plain.id
        })

      {:ok, wanted} =
        Wanting.want(editor, %{
          artist_id: artist.id,
          source: "musicbrainz",
          item_type: "release-group",
          item_id: @group,
          title: "Blackjazz"
        })

      :ok = Wanting.search(wanted)

      assert [%Download{protocol: "soulseek", indexer: "Soulseek: goodrips", automatic: true}] =
               Repo.all(Download)

      assert Repo.reload!(wanted).soulseek_searched_at
    end

    test "Wanted is searched again on Soulseek with back-off" do
      now = ~U[2026-11-18 12:00:00Z]

      wanted = fn wanted_days_ago, searched_hours_ago ->
        %Wanted{
          inserted_at: DateTime.add(now, -wanted_days_ago * 86_400),
          soulseek_searched_at:
            searched_hours_ago && DateTime.add(now, -searched_hours_ago * 3600)
        }
      end

      assert Wanting.soulseek_due?(wanted.(0, nil), now)
      assert Wanting.soulseek_due?(wanted.(2, 24), now)
      refute Wanting.soulseek_due?(wanted.(2, 12), now)
      refute Wanting.soulseek_due?(wanted.(10, 48), now)
      assert Wanting.soulseek_due?(wanted.(10, 72), now)
      refute Wanting.soulseek_due?(wanted.(60, 120), now)
      assert Wanting.soulseek_due?(wanted.(60, 168), now)
    end
  end
end
