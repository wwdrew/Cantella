defmodule Cantella.Catalogue.FileDisagreementTest do
  use Cantella.DataCase, async: false

  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures

  alias Cantella.{Library, Repo}
  alias Cantella.Catalogue.{FileDisagreement, Release}

  @moduletag :tmp_dir

  defp scan!(admin, root) do
    {:ok, _} = Library.start_scan(admin, root)
    for queue <- [:scans, :inspect, :catalogue], do: Oban.drain_queue(queue: queue)
  end

  defp file!(dir, album, n, extra, disc \\ 1) do
    audio_file!(Path.join([dir, album, "#{disc}-#{n}.flac"]),
      tags:
        Map.merge(
          %{artist: "Band", album: album, title: "T#{n}", track: n, disc: disc, date: "1999"},
          extra
        ),
      seconds: n / 10
    )
  end

  test "files of one album tagged from different editions are named, with the fields", %{
    tmp_dir: dir
  } do
    admin = scope_fixture(:admin)
    {:ok, root} = Library.create_storage_root(admin, %{name: "Music", path: dir})

    # (A differing release ID, barcode or catalogue number would split the album in two.)
    file!(dir, "Remedy", 1, %{LABEL: "XL Recordings", RELEASECOUNTRY: "AU"})
    file!(dir, "Remedy", 2, %{LABEL: "Shock Records", RELEASECOUNTRY: "XW"})
    file!(dir, "Remedy", 3, %{})

    # Nothing legitimately differs here: dates and a file with no value say nothing.
    file!(dir, "Fine", 1, %{RELEASECOUNTRY: "GB", DATE: "2000"})
    file!(dir, "Fine", 2, %{RELEASECOUNTRY: "GB", DATE: "2001"})
    file!(dir, "Fine", 3, %{})

    scan!(admin, root)

    remedy = Repo.get_by!(Release, title: "Remedy")
    assert %{} = found = FileDisagreement.by_release()
    assert found[remedy.id] == ["country", "label"]
    assert map_size(found) == 1

    # It shows on the album as something to check, and can be marked fine.
    Cantella.Severity.Releases.invalidate()

    assert %{level: :differs, reasons: reasons} =
             Cantella.Severity.Releases.states(admin)[remedy.id]

    assert Enum.any?(reasons, &(&1.kind == :files_disagree and &1.title =~ "country, label"))

    :ok = Cantella.Severity.Releases.acknowledge(admin, remedy.id, :files_disagree)
    %{reasons: left} = Cantella.Severity.Releases.states(admin)[remedy.id]
    refute Enum.any?(left, &(&1.kind == :files_disagree))
  end

  test "a catalogue number differing between discs is not a disagreement", %{tmp_dir: dir} do
    admin = scope_fixture(:admin)
    {:ok, root} = Library.create_storage_root(admin, %{name: "Music", path: dir})

    file!(dir, "Baptism", 1, %{CATALOGNUMBER: "PHCD-29"}, 1)
    file!(dir, "Baptism", 1, %{CATALOGNUMBER: "PHCD-29X"}, 2)
    scan!(admin, root)

    assert FileDisagreement.by_release() == %{}
  end
end
