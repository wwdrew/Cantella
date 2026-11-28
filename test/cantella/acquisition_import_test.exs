defmodule Cantella.AcquisitionImportTest do
  # MusicBrainz's contact and AcoustID's key are app-wide config.
  use Cantella.DataCase, async: false
  use Oban.Testing, repo: Cantella.Repo

  import Cantella.AcquisitionFixtures
  import Cantella.AudioFixtures

  alias Cantella.{Acquisition, Library, Repo}
  alias Cantella.Acquisition.{Download, Import}
  alias Cantella.Library.AudioFile
  alias Cantella.Tagging.TagChange

  @moduletag :tmp_dir

  @release "11111111-2222-3333-4444-555555555555"
  @group "cd5183e5-d9b2-44f2-8a66-63a20c08614c"
  @fisheye "aaaaaaaa-0000-0000-0000-000000000001"
  @madness "aaaaaaaa-0000-0000-0000-000000000002"

  setup %{tmp_dir: tmp_dir} do
    Cantella.MusicBrainzFixtures.connect_musicbrainz()
    Cantella.AcoustIDFixtures.connect_acoustid()
    stub_acquisition()
    Req.Test.stub(Cantella.Artwork.Client, &Plug.Conn.send_resp(&1, 404, ""))

    # AcoustID knows "01" and "02" by their sound; "03" it doesn't.
    Req.Test.stub(Cantella.AcoustID.Client, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)

      results =
        case URI.decode_query(body)["fingerprint"] do
          "01" -> [result(@fisheye, "acoustid-1")]
          "02" -> [result(@madness, "acoustid-2")]
          _ -> []
        end

      Req.Test.json(conn, %{"status" => "ok", "results" => results})
    end)

    Req.Test.stub(Cantella.MusicBrainz.Client, fn
      %{request_path: "/ws/2/release/" <> @release} = conn -> Req.Test.json(conn, release())
      conn -> conn |> Plug.Conn.put_status(404) |> Req.Test.json(%{})
    end)

    admin = Cantella.AccountsFixtures.scope_fixture(:admin)
    editor = Cantella.AccountsFixtures.scope_fixture(:editor)
    music = Path.join(tmp_dir, "music")
    downloads = Path.join(tmp_dir, "downloads")
    File.mkdir_p!(music)
    {:ok, root} = Library.create_storage_root(admin, %{name: "Music", path: music})

    folder = Path.join(downloads, "Shining - Blackjazz (2010) [FLAC]")

    # Tagged badly, as downloads often are.
    for {name, title} <- [{"01 Fisheye.flac", "track1"}, {"02 The Madness.flac", "track2"}] do
      audio_file!(Path.join(folder, name),
        tags: %{artist: "shining", album: "blackjazz [flac]", title: title},
        seconds: 1
      )
    end

    File.write!(Path.join(folder, "Shining - Blackjazz.log"), "Exact Audio Copy V1.0")
    File.write!(Path.join(folder, "torrent.nfo"), "ignored")

    qbit = qbittorrent_fixture(downloads)

    download =
      Repo.insert!(%Download{
        download_client_id: qbit.id,
        client_ref: "bbb",
        title: "Shining - Blackjazz (2010) [FLAC]",
        protocol: "torrent",
        status: :downloading,
        target_source: "discogs",
        target_type: "master",
        target_id: "227594",
        target_title: "Blackjazz",
        grabbed_by_id: editor.user.id
      })

    %{
      root: root,
      admin: admin,
      editor: editor,
      folder: folder,
      music: music,
      download: download,
      qbit: qbit
    }
  end

  defp result(recording, acoustid) do
    %{
      "id" => Cantella.AcoustIDFixtures.uuid(acoustid),
      "score" => 0.98,
      "recordings" => [
        %{
          "id" => recording,
          "releases" => [
            %{
              "id" => @release,
              "mediums" => [%{"position" => 1, "tracks" => [%{"position" => 1}]}]
            }
          ]
        }
      ]
    }
  end

  defp release(tracks \\ default_tracks()) do
    %{
      "id" => @release,
      "title" => "Blackjazz",
      "date" => "2010-01-18",
      "country" => "NO",
      "barcode" => "7090014381281",
      "status" => "Official",
      "text-representation" => %{"language" => "eng", "script" => "Latn"},
      "artist-credit" => [
        %{"name" => "Shining", "artist" => %{"id" => "shining-mbid", "name" => "Shining"}}
      ],
      "release-group" => %{
        "id" => @group,
        "title" => "Blackjazz",
        "primary-type" => "Album",
        "first-release-date" => "2010-01-18"
      },
      "label-info" => [
        %{"catalog-number" => "INDIE045CD", "label" => %{"name" => "Indie Recordings"}}
      ],
      "media" => [%{"format" => "CD", "position" => 1, "tracks" => tracks}]
    }
  end

  defp default_tracks do
    [
      %{
        "position" => 1,
        "title" => "Fisheye",
        "length" => 1000,
        "recording" => %{
          "id" => @fisheye,
          "relations" => [
            %{
              "type" => "composer",
              "artist" => %{"name" => "Jørgen Munkeby"}
            }
          ]
        }
      },
      %{
        "position" => 2,
        "title" => "The Madness and the Damage Done",
        "length" => 1000,
        "recording" => %{"id" => @madness}
      }
    ]
  end

  # qBittorrent reports it finished, seeding from the download folder.
  defp finish_downloading(state \\ "uploading") do
    stub_acquisition(fn
      %{host: "qbit", request_path: "/api/v2/torrents/info"} = conn ->
        if Plug.Conn.get_req_header(conn, "cookie") == ["SID=qbit-session"] do
          Req.Test.json(conn, [
            %{
              "hash" => "bbb",
              "state" => state,
              "progress" => 1,
              "size" => 100,
              "amount_left" => 0,
              "eta" => 8_640_000,
              "content_path" => "/downloads/Shining - Blackjazz (2010) [FLAC]"
            }
          ])
        end

      _ ->
        nil
    end)

    :ok = Acquisition.refresh()
  end

  # Everything an import sets off, as the queues would run it.
  defp run_import do
    for _round <- 1..4,
        queue <- [:acquisition, :scans, :inspect, :catalogue, :tags, :catalogue, :acquisition] do
      Oban.drain_queue(queue: queue, with_scheduled: true, with_safety: false)
    end
  end

  test "a sure match is copied in, named, tagged from MusicBrainz, and the download is left as it was",
       %{download: download, folder: folder, music: music, root: root} do
    before = File.read!(Path.join(folder, "01 Fisheye.flac"))
    finish_downloading()

    assert_enqueued(
      worker: Cantella.Acquisition.Worker,
      args: %{"task" => "import", "download_id" => download.id}
    )

    run_import()

    download = Repo.reload!(download)
    assert download.status == :imported, inspect(download.problems)
    assert download.storage_root_id == root.id
    assert download.match["release_id"] == @release

    album = Path.join([music, "Shining", "Blackjazz"])

    assert File.ls!(album) |> Enum.sort() == [
             "01 Fisheye.flac",
             "02 The Madness and the Damage Done.flac",
             "Shining - Blackjazz.log"
           ]

    # The torrent's own files are untouched, so it keeps seeding.
    assert File.read!(Path.join(folder, "01 Fisheye.flac")) == before

    file = Repo.get_by!(AudioFile, relative_path: "Shining/Blackjazz/01 Fisheye.flac")
    values = Cantella.Tagging.tag_values(file)
    assert values.album == "Blackjazz"
    assert values.title == "Fisheye"
    assert values.catalog_number == "INDIE045CD"
    assert values.release_mbid == @release
    assert values.recording_mbid == @fisheye
    assert values.track == {1, 2}
    assert values.composer == "Jørgen Munkeby"
    assert values.language == "eng"
    assert values.script == "Latn"
    assert values.release_status == "official"

    # Its Baseline is the file as it downloaded; the tagging is one
    # Tag Change, which can be undone.
    change = Repo.get!(TagChange, download.tag_change_id)
    assert {change.kind, change.status} == {:import, :completed}
    baseline = Cantella.TagSnapshots.get_baseline(file)
    assert baseline.file_hash == :crypto.hash(:sha256, before)

    release = Repo.get!(Cantella.Catalogue.Release, download.release_id)
    assert release.title == "Blackjazz"
  end

  test "once qBittorrent stops it after seeding, it's taken out with its files", %{
    download: download
  } do
    finish_downloading()
    run_import()
    test = self()

    stub_acquisition(fn
      %{host: "qbit", request_path: "/api/v2/torrents/info"} = conn ->
        Req.Test.json(conn, [%{"hash" => "bbb", "state" => "stoppedUP", "progress" => 1}])

      %{host: "qbit", request_path: "/api/v2/torrents/delete"} = conn ->
        {:ok, body, _conn} = Plug.Conn.read_body(conn)
        send(test, {:deleted, URI.decode_query(body)})
        Plug.Conn.send_resp(conn, 200, "")

      _ ->
        nil
    end)

    :ok = Acquisition.refresh()
    assert_received {:deleted, %{"hashes" => "bbb", "deleteFiles" => "true"}}
    assert Repo.reload!(download).cleared_at
  end

  test "a missing track waits for an Editor, who can import it with the edition or as it is", %{
    download: download,
    editor: editor,
    music: music
  } do
    three =
      default_tracks() ++
        [
          %{
            "position" => 3,
            "title" => "Exit Sun",
            "length" => 1000,
            "recording" => %{"id" => "aaaaaaaa-0000-0000-0000-000000000003"}
          }
        ]

    Req.Test.stub(Cantella.MusicBrainz.Client, fn conn -> Req.Test.json(conn, release(three)) end)
    finish_downloading()
    run_import()

    download = Repo.reload!(download)
    assert download.status == :waiting

    assert download.problems == [
             "It has 2 audio files; this edition has 3 tracks.",
             "Track 3, “Exit Sun”, isn't in it."
           ]

    assert Acquisition.waiting() == ["Shining - Blackjazz (2010) [FLAC]"]
    refute File.exists?(Path.join(music, "Shining"))

    {:ok, _} = Import.accept(editor, download)
    run_import()

    assert %{status: :imported, decided_by_id: decided} = Repo.reload!(download)
    assert decided == editor.user.id
    assert File.exists?(Path.join([music, "Shining", "Blackjazz", "01 Fisheye.flac"]))
  end

  test "as it is, it's named from its own tags and not tagged", %{
    download: download,
    editor: editor,
    music: music
  } do
    Cantella.MusicBrainzFixtures.connect_musicbrainz()
    Application.delete_env(:cantella, :musicbrainz_contact)
    finish_downloading()
    run_import()

    download = Repo.reload!(download)
    assert download.status == :waiting

    assert download.problems == [
             "MusicBrainz isn't connected, so the files can't be matched to an edition."
           ]

    {:ok, _} = Import.as_is(editor, download, "bootleg")
    run_import()

    download = Repo.reload!(download)
    assert {download.status, download.tag_change_id} == {:imported, nil}

    # Marked as it was imported: an Uncatalogued Release, a bootleg.
    release = Repo.get!(Cantella.Catalogue.Release, download.release_id)

    assert {release.uncatalogued_kind, release.uncatalogued_note} ==
             {"bootleg", "Downloaded: #{download.title}"}

    assert File.ls!(Path.join([music, "shining", "blackjazz [flac]"])) |> Enum.sort() == [
             "Shining - Blackjazz.log",
             "track1.flac",
             "track2.flac"
           ]
  end

  test "nothing is overwritten", %{download: download, music: music} do
    File.mkdir_p!(Path.join([music, "Shining", "Blackjazz"]))
    File.write!(Path.join([music, "Shining", "Blackjazz", "01 Fisheye.flac"]), "mine")
    finish_downloading()
    run_import()

    download = Repo.reload!(download)
    assert download.status == :waiting
    assert [problem] = download.problems
    assert problem =~ "Shining/Blackjazz/01 Fisheye.flac is already in Music"
    assert File.read!(Path.join([music, "Shining", "Blackjazz", "01 Fisheye.flac"])) == "mine"
  end

  test "Cantella can't see the files without a Remote Path Mapping", %{
    download: download,
    qbit: qbit,
    editor: editor,
    folder: folder
  } do
    qbit |> Ecto.Changeset.change(path_mappings: []) |> Repo.update!()
    finish_downloading()
    run_import()

    download = Repo.reload!(download)
    assert download.status == :waiting
    assert [problem] = download.problems
    assert problem =~ "Cantella can't see /downloads/Shining - Blackjazz (2010) [FLAC]"

    # With the mapping added, Check again finds the files.
    qbit
    |> Ecto.Changeset.change(
      path_mappings: [%{remote: "/downloads", local: Path.dirname(folder)}]
    )
    |> Repo.update!()

    {:ok, checking} = Import.recheck(editor, Repo.reload!(download))
    assert checking.status == :checking
    run_import()
    download = Repo.reload!(download)
    assert {download.status, download.local_path} == {:imported, folder}
  end

  test "a check that crashes waits with what went wrong, never stuck Checking", %{
    download: download,
    folder: folder
  } do
    locked = Path.join(folder, "Scans")
    File.mkdir_p!(locked)
    File.chmod!(locked, 0o000)
    on_exit(fn -> File.chmod(locked, 0o755) end)

    finish_downloading()
    run_import()

    download = Repo.reload!(download)
    assert download.status == :waiting
    assert [problem] = download.problems
    assert problem =~ "Checking stopped: could not list directory"
  end

  test "a Usenet download is moved in, and cleared from SABnzbd's history", %{
    download: download,
    folder: folder,
    music: music,
    tmp_dir: tmp_dir
  } do
    sab = sabnzbd_fixture(Path.join(tmp_dir, "downloads"))
    test = self()

    download =
      download
      |> Ecto.Changeset.change(
        download_client_id: sab.id,
        client_ref: "SABnzbd_nzo_1",
        protocol: "usenet"
      )
      |> Repo.update!()

    stub_acquisition(fn
      %{host: "sab", query_params: %{"mode" => "history", "name" => "delete"} = params} = conn ->
        send(test, {:cleared, params["value"]})
        Req.Test.json(conn, %{"status" => true})

      %{host: "sab", query_params: %{"mode" => "history"}} = conn ->
        Req.Test.json(conn, %{
          "history" => %{
            "slots" => [
              %{
                "nzo_id" => "SABnzbd_nzo_1",
                "status" => "Completed",
                "storage" => "/downloads/Shining - Blackjazz (2010) [FLAC]"
              }
            ]
          }
        })

      _ ->
        nil
    end)

    :ok = Acquisition.refresh()
    run_import()

    assert Repo.reload!(download).status == :imported
    assert File.exists?(Path.join([music, "Shining", "Blackjazz", "01 Fisheye.flac"]))
    refute File.exists?(Path.join(folder, "01 Fisheye.flac"))
    assert_received {:cleared, "SABnzbd_nzo_1"}
  end

  test "a Soulseek download is moved in, and its transfers cleared from slskd", %{
    download: download,
    music: music,
    tmp_dir: tmp_dir,
    folder: folder
  } do
    batch = Ecto.UUID.generate()
    slskd = slskd_fixture(Path.join(tmp_dir, "slskd"))

    # slskd put the folder's files in the destination Cantella named.
    landed = Path.join([tmp_dir, "slskd", "cantella", batch])
    File.mkdir_p!(Path.dirname(landed))
    File.rename!(folder, landed)

    download =
      download
      |> Ecto.Changeset.change(
        download_client_id: slskd.id,
        client_ref: batch,
        protocol: "soulseek"
      )
      |> Repo.update!()

    test = self()

    transfer = fn id ->
      %{
        "id" => id,
        "batchId" => batch,
        "username" => "goodrips",
        "size" => 1,
        "bytesTransferred" => 1,
        "state" => "Completed, Succeeded"
      }
    end

    stub_acquisition(fn
      %{host: "slskd", method: "GET", request_path: "/api/v0/transfers/downloads"} = conn ->
        Req.Test.json(conn, [
          %{
            "username" => "goodrips",
            "directories" => [%{"files" => [transfer.("t1"), transfer.("t2")]}]
          }
        ])

      %{
        host: "slskd",
        method: "DELETE",
        request_path: "/api/v0/transfers/downloads/goodrips/" <> id
      } = conn ->
        send(test, {:removed, id, conn.query_string})
        Plug.Conn.send_resp(conn, 204, "")

      _ ->
        nil
    end)

    :ok = Acquisition.refresh()
    run_import()

    assert Repo.reload!(download).status == :imported
    assert File.exists?(Path.join([music, "Shining", "Blackjazz", "01 Fisheye.flac"]))
    refute File.exists?(Path.join(landed, "01 Fisheye.flac"))
    assert_received {:removed, "t1", "remove=true"}
    assert_received {:removed, "t2", "remove=true"}
  end

  test "a FLAC made from a low-bitrate MP3 is never imported without an Editor", %{
    download: download,
    folder: folder,
    tmp_dir: tmp_dir
  } do
    mp3 = Path.join(tmp_dir, "lossy.mp3")
    path = Path.join(folder, "01 Fisheye.flac")
    run = &({_, 0} = System.cmd("ffmpeg", ~w(-v error -y) ++ &1, stderr_to_stdout: true))

    run.(
      ~w(-f lavfi -i anoisesrc=d=8:c=pink:r=44100:a=0.3 -ac 2 -c:a libmp3lame -b:a 128k) ++ [mp3]
    )

    run.(["-i", mp3, "-metadata", "title=track1", path])

    finish_downloading()
    run_import()

    download = Repo.reload!(download)
    assert download.status == :waiting

    assert "1 of 2 files look like they were made from lossy audio: their sound stops below 20 kHz, as MP3s at 128 kbps or so do." in download.problems
  end

  test "files of a format the Quality Profile doesn't accept wait, whatever the title said", %{
    download: download,
    folder: folder
  } do
    Repo.insert!(%Cantella.Acquisition.QualityProfile{
      name: "Lossless",
      qualities: ["flac_24", "flac"],
      cutoff: "flac"
    })

    for name <- File.ls!(folder),
        String.ends_with?(name, ".flac"),
        do: File.rm!(Path.join(folder, name))

    audio_file!(Path.join(folder, "01 Fisheye.mp3"),
      tags: %{artist: "Shining", album: "Blackjazz", title: "Fisheye"},
      seconds: 1
    )

    finish_downloading()
    run_import()

    download = Repo.reload!(download)
    assert download.status == :waiting

    assert "1 of 1 files are MP3, which the Lossless Quality Profile doesn't accept." in download.problems
  end

  describe "lossless and lossy libraries (#132)" do
    setup %{root: root, admin: admin, tmp_dir: tmp_dir} do
      {:ok, lossless} = Library.change_holds(admin, root, %{"holds" => "lossless"})
      lossy_path = Path.join(tmp_dir, "lossy")
      File.mkdir_p!(lossy_path)
      {:ok, lossy} = Library.create_storage_root(admin, %{name: "Phone", path: lossy_path})
      {:ok, lossy} = Library.change_holds(admin, lossy, %{"holds" => "lossy"})
      %{lossless: lossless, lossy: lossy}
    end

    test "a FLAC download goes to the Lossless library", %{download: download, lossless: lossless} do
      finish_downloading()
      run_import()
      assert %{status: :imported, storage_root_id: id} = Repo.reload!(download)
      assert id == lossless.id
    end

    test "an MP3 download goes to the Lossy library, and with none it waits", %{
      download: download,
      folder: folder,
      editor: editor,
      lossy: lossy,
      admin: admin
    } do
      for name <- File.ls!(folder),
          String.ends_with?(name, ".flac"),
          do: File.rm!(Path.join(folder, name))

      for {name, title} <- [{"01 Fisheye.mp3", "Fisheye"}, {"02 Madness.mp3", "Madness"}] do
        audio_file!(Path.join(folder, name),
          tags: %{artist: "Shining", album: "Blackjazz", title: title},
          seconds: 1
        )
      end

      {:ok, no_lossy} = Library.change_holds(admin, lossy, %{"holds" => "lossless"})
      Application.delete_env(:cantella, :musicbrainz_contact)
      finish_downloading()
      run_import()

      # Without MusicBrainz it waits; imported as it is, there's nowhere for MP3s.
      download = Repo.reload!(download)
      assert download.status == :waiting
      {:ok, _} = Import.as_is(editor, download)

      assert Repo.reload!(download).problems == [
               "There's no Lossy library Cantella can write to. Set a Storage Root to hold Lossy audio, or Any, in Storage Roots."
             ]

      {:ok, _} = Library.change_holds(admin, no_lossy, %{"holds" => "lossy"})
      {:ok, _} = Import.as_is(editor, Repo.reload!(download))
      run_import()
      assert %{status: :imported, storage_root_id: id} = Repo.reload!(download)
      assert id == lossy.id
    end

    test "a download of both kinds waits", %{download: download, folder: folder, editor: editor} do
      audio_file!(Path.join(folder, "03 Exit Sun.mp3"), tags: %{title: "Exit Sun"}, seconds: 1)
      Application.delete_env(:cantella, :musicbrainz_contact)
      finish_downloading()
      run_import()

      download = Repo.reload!(download)
      {:ok, _} = Import.as_is(editor, download)

      assert Repo.reload!(download).problems == [
               "It has both lossless and lossy files, which belong in different libraries. Import them separately."
             ]
    end
  end
end
