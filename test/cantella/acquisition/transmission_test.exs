defmodule Cantella.Acquisition.TransmissionTest do
  use Cantella.DataCase, async: true

  import Cantella.AcquisitionFixtures

  alias Cantella.Acquisition
  alias Cantella.Acquisition.{Download, Torrent}
  alias Cantella.Acquisition.Clients.Transmission

  @moduletag :tmp_dir

  setup do
    stub_acquisition()
    Process.put(:transmission_test, self())
    %{scope: Cantella.AccountsFixtures.scope_fixture(:admin)}
  end

  test "a health check logs in, and looks for the category's folder", %{tmp_dir: tmp_dir} do
    unmapped = Acquisition.check_client(transmission_fixture())
    assert unmapped.version == "4.0.6"
    assert [problem] = unmapped.problems
    assert problem =~ "downloads into /downloads/cantella, which Cantella can't see"

    File.mkdir_p!(Path.join(tmp_dir, "cantella"))
    assert Acquisition.check_client(transmission_fixture(tmp_dir)).problems == []

    wrong = transmission_fixture() |> Ecto.Changeset.change(password: "nope") |> Repo.update!()
    assert {:error, "Transmission refused the username or password"} = Transmission.check(wrong)
  end

  test "a torrent is uploaded into the category's folder and known by its hash" do
    client = transmission_fixture()
    {bytes, hash} = torrent()

    assert {:ok, ^hash} = Transmission.add(client, {:file, bytes}, "Shining - Blackjazz")
    assert_received {:transmission, "torrent-add", arguments}
    assert arguments["download-dir"] == "/downloads/cantella"
    assert Base.decode64!(arguments["metainfo"]) == bytes

    magnet = "magnet:?xt=urn:btih:#{String.duplicate("c", 40)}&dn=Blackjazz"
    assert {:ok, ref} = Transmission.add(client, {:magnet, magnet}, "Blackjazz")
    assert ref == String.duplicate("c", 40)
    assert_received {:transmission, "torrent-add", %{"filename" => ^magnet}}

    assert {:ok, ^hash} = Torrent.info_hash(bytes)
  end

  test "only the category's torrents are followed, through to seeding done and removed", %{
    scope: scope
  } do
    client = transmission_fixture("/mnt/downloads")

    torrent = fn hash, attrs ->
      Map.merge(
        %{
          "hashString" => hash,
          "name" => "Shining - Blackjazz",
          "downloadDir" => "/downloads/cantella/",
          "status" => 4,
          "percentDone" => 0.5,
          "sizeWhenDone" => 100,
          "leftUntilDone" => 50,
          "eta" => 60,
          "error" => 0,
          "errorString" => "",
          "isFinished" => false
        },
        attrs
      )
    end

    stub_acquisition(fn
      %{host: "transmission"} = conn ->
        transmission(conn, [
          torrent.("aaa", %{}),
          torrent.("bbb", %{"status" => 6, "percentDone" => 1, "leftUntilDone" => 0}),
          torrent.("ccc", %{"error" => 3, "errorString" => "No space left on device"}),
          torrent.("ddd", %{
            "status" => 0,
            "percentDone" => 1,
            "leftUntilDone" => 0,
            "isFinished" => true
          }),
          # Someone else's, in Transmission's own folder.
          torrent.("eee", %{"downloadDir" => "/downloads"})
        ])

      _ ->
        nil
    end)

    {:ok, items} = Transmission.items(client)
    by_ref = Map.new(items, &{&1.ref, &1})
    assert Map.keys(by_ref) |> Enum.sort() == ~w(aaa bbb ccc ddd)

    assert %{status: :downloading, progress: 0.5, eta_seconds: 60, client_status: "downloading"} =
             by_ref["aaa"]

    assert %{status: :completed, path: "/downloads/cantella/Shining - Blackjazz"} = by_ref["bbb"]
    refute by_ref["bbb"].seeding_done
    assert %{status: :failed, error: "Transmission: No space left on device"} = by_ref["ccc"]
    assert by_ref["ddd"].seeding_done

    # Imported and stopped at its seeding goal: taken out, with its files.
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
    assert_received {:transmission, "torrent-remove", %{"ids" => ["ddd"]}}
  end
end
