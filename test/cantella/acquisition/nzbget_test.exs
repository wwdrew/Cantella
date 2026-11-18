defmodule Cantella.Acquisition.NZBGetTest do
  use Cantella.DataCase, async: true

  import Cantella.AcquisitionFixtures

  alias Cantella.Acquisition
  alias Cantella.Acquisition.Clients.NZBGet

  setup do
    stub_acquisition()
    Process.put(:nzbget_test, self())
    :ok
  end

  test "a health check finds the category's folder, or says the category is missing" do
    client = nzbget_fixture(System.tmp_dir!())

    assert {:ok, %{version: "24.3", download_dir: "/downloads/music", problems: []}} =
             NZBGet.check(client)

    other = client |> Ecto.Changeset.change(category: "lidarr") |> Repo.update!()

    assert {:ok, %{download_dir: "/downloads/completed", problems: [problem]}} =
             NZBGet.check(other)

    assert problem =~ "no “lidarr” category"

    wrong = client |> Ecto.Changeset.change(password: "nope") |> Repo.update!()
    assert {:error, "NZBGet refused the username or password"} = NZBGet.check(wrong)
  end

  test "an NZB is uploaded under the category, and known by its NZBID" do
    client = nzbget_fixture()
    nzb = nzb()

    assert {:ok, "42"} = NZBGet.add(client, {:file, nzb}, "Shining-Blackjazz-FLAC-2010")

    assert_received {:nzbget, "append",
                     ["Shining-Blackjazz-FLAC-2010.nzb", encoded, "cantella" | _]}

    assert Base.decode64!(encoded) == nzb
    assert {:error, _} = NZBGet.add(client, {:magnet, "magnet:?xt=urn:btih:abc"}, "x")
  end

  test "the category's jobs, queued to finished or failed, and removed from the history" do
    client = nzbget_fixture("/mnt/downloads")

    queue = [
      %{
        "NZBID" => 1,
        "Category" => "cantella",
        "Status" => "DOWNLOADING",
        "FileSizeLo" => 100_000_000,
        "FileSizeHi" => 0,
        "RemainingSizeLo" => 25_000_000,
        "RemainingSizeHi" => 0
      },
      %{"NZBID" => 2, "Category" => "cantella", "Status" => "UNPACKING", "FileSizeLo" => 10},
      %{"NZBID" => 3, "Category" => "Movies", "Status" => "DOWNLOADING"}
    ]

    history = [
      %{
        "NZBID" => 4,
        "Category" => "cantella",
        "Status" => "SUCCESS/ALL",
        "DestDir" => "/downloads/music/Shining-Blackjazz.#4",
        "FinalDir" => "",
        "FileSizeLo" => 1,
        "FileSizeHi" => 1
      },
      %{"NZBID" => 5, "Category" => "cantella", "Status" => "FAILURE/PAR"}
    ]

    stub_acquisition(fn
      %{host: "nzbget"} = conn -> nzbget(conn, queue, history)
      _ -> nil
    end)

    {:ok, items} = NZBGet.items(client)
    by_ref = Map.new(items, &{&1.ref, &1})
    assert Map.keys(by_ref) |> Enum.sort() == ~w(1 2 4 5)

    assert %{status: :downloading, progress: 0.75, eta_seconds: 25, size_left: 25_000_000} =
             by_ref["1"]

    assert %{status: :downloading, progress: 0.99, client_status: "UNPACKING"} = by_ref["2"]

    assert %{status: :completed, path: "/downloads/music/Shining-Blackjazz.#4"} = by_ref["4"]
    assert by_ref["4"].size == 4_294_967_297
    assert %{status: :failed, error: "NZBGet couldn't finish it (FAILURE/PAR)"} = by_ref["5"]

    assert :ok = NZBGet.remove(client, "4")
    assert_received {:nzbget, "editqueue", ["HistoryFinalDelete", 0, "", [4]]}
    assert :ok = NZBGet.remove(client, "1")
    assert_received {:nzbget, "editqueue", ["GroupFinalDelete", 0, "", [1]]}

    assert Acquisition.check_client(client).problems != []
  end
end
