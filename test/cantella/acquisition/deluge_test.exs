defmodule Cantella.Acquisition.DelugeTest do
  use Cantella.DataCase, async: true

  import Cantella.AcquisitionFixtures

  alias Cantella.Acquisition
  alias Cantella.Acquisition.Download
  alias Cantella.Acquisition.Clients.Deluge

  setup do
    stub_acquisition()
    Process.put(:deluge_test, self())
    %{scope: Cantella.AccountsFixtures.scope_fixture(:admin)}
  end

  test "a health check logs in, connects the Web UI, and needs the Label plugin" do
    client = deluge_fixture(System.tmp_dir!())
    assert %{version: "2.1.1", problems: []} = Acquisition.check_client(client)

    stub_acquisition(fn
      %{host: "deluge"} = conn -> deluge(conn, %{}, plugins: [], connected: false)
      _ -> nil
    end)

    assert {:ok, %{problems: [problem]}} = Deluge.check(client)
    assert problem =~ "Label plugin is off"
    assert_received {:deluge, "web.connect", ["host-1"]}

    wrong = client |> Ecto.Changeset.change(password: "nope") |> Repo.update!()
    assert {:error, "Deluge refused the password"} = Deluge.check(wrong)
  end

  test "a torrent is uploaded, labelled with the category (made if missing), known by its hash" do
    client = deluge_fixture()
    {bytes, hash} = torrent()

    assert {:ok, ^hash} = Deluge.add(client, {:file, bytes}, "Shining - Blackjazz")
    assert_received {:deluge, "label.add", ["cantella"]}
    assert_received {:deluge, "core.add_torrent_file", [_name, encoded, %{}]}
    assert Base.decode64!(encoded) == bytes
    assert_received {:deluge, "label.set_torrent", [^hash, "cantella"]}

    magnet = "magnet:?xt=urn:btih:#{String.duplicate("c", 40)}&dn=Blackjazz"
    assert {:ok, ref} = Deluge.add(client, {:magnet, magnet}, "Blackjazz")
    assert ref == String.duplicate("c", 40)
  end

  test "the label's torrents are followed, through to seeding done and removed", %{scope: scope} do
    client = deluge_fixture("/mnt/downloads")

    torrent = fn hash, attrs ->
      {hash,
       Map.merge(
         %{
           "hash" => hash,
           "name" => "Shining - Blackjazz",
           "save_path" => "/downloads",
           "state" => "Downloading",
           "progress" => 50.0,
           "total_size" => 100,
           "total_done" => 50,
           "eta" => 60,
           "message" => "OK",
           "is_finished" => false,
           "ratio" => 0.0,
           "stop_at_ratio" => true,
           "stop_ratio" => 2.0,
           "is_auto_managed" => true
         },
         attrs
       )}
    end

    torrents =
      Map.new([
        torrent.("aaa", %{}),
        torrent.("bbb", %{"state" => "Seeding", "progress" => 100.0, "total_done" => 100}),
        torrent.("ccc", %{"state" => "Error", "message" => "No space left on device"}),
        torrent.("ddd", %{
          "state" => "Paused",
          "progress" => 100.0,
          "total_done" => 100,
          "ratio" => 2.1
        })
      ])

    stub_acquisition(fn
      %{host: "deluge"} = conn -> deluge(conn, torrents)
      _ -> nil
    end)

    {:ok, items} = Deluge.items(client)
    assert_received {:deluge, "core.get_torrents_status", [%{"label" => "cantella"}, _fields]}
    by_ref = Map.new(items, &{&1.ref, &1})

    assert %{status: :downloading, progress: 0.5, eta_seconds: 60, size_left: 50} = by_ref["aaa"]
    assert %{status: :completed, path: "/downloads/Shining - Blackjazz"} = by_ref["bbb"]
    refute by_ref["bbb"].seeding_done
    assert %{status: :failed, error: "Deluge: No space left on device"} = by_ref["ccc"]
    assert by_ref["ddd"].seeding_done

    seeded =
      Repo.insert!(%Download{
        download_client_id: client.id,
        client_ref: "ddd",
        title: "Shining - Blackjazz",
        protocol: "torrent",
        status: :imported,
        grabbed_by_id: scope.user.id
      })

    :ok = Acquisition.refresh()
    assert Repo.reload!(seeded).cleared_at
    assert_received {:deluge, "core.remove_torrent", ["ddd", true]}
  end
end
