defmodule Cantella.MixedYearsTest do
  # A compilation tagged with each song's own year is still one album.
  use Cantella.DataCase, async: false

  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures

  alias Cantella.{Library, Repo}
  alias Cantella.Catalogue.Release

  @moduletag :tmp_dir

  @folder "Jane's Addiction/A Cabinet Of Curiosities"

  setup %{tmp_dir: dir} do
    %{admin: scope_fixture(:admin), dir: dir}
  end

  defp track!(dir, path, album, title, number, year, extra \\ %{}) do
    audio_file!(Path.join(dir, path),
      tags:
        Map.merge(
          %{
            artist: "Jane's Addiction",
            album_artist: "Jane's Addiction",
            album: album,
            title: title,
            track: "#{number}",
            date: "#{year}"
          },
          extra
        ),
      seconds: (number + year - 1980) / 100
    )
  end

  defp scan!(admin, root) do
    {:ok, _} = Library.start_scan(admin, root)
    for queue <- [:scans, :inspect, :catalogue], do: Oban.drain_queue(queue: queue)
  end

  defp root!(admin, dir) do
    {:ok, root} = Library.create_storage_root(admin, %{name: "Music", path: dir})
    scan!(admin, root)
    root
  end

  defp albums, do: Repo.all(Release) |> Enum.map(&{&1.title, &1.year}) |> Enum.sort()

  test "one folder's album is one album, dated by its latest song", %{admin: admin, dir: dir} do
    disc = &%{disc: "#{&1}"}
    track!(dir, "#{@folder}/CD1/01.flac", "Cabinet", "Jane Says", 1, 1986, disc.(1))
    track!(dir, "#{@folder}/CD1/02.flac", "Cabinet", "Mountain Song", 2, 1987, disc.(1))
    track!(dir, "#{@folder}/CD2/01.flac", "Cabinet", "Ripple", 1, 1991, disc.(2))
    track!(dir, "#{@folder}/CD3/01.flac", "Cabinet", "Drum Intro", 1, 2009, disc.(3))
    root = root!(admin, dir)

    assert albums() == [{"Cabinet", 2009}]
    release = Repo.one!(Release)

    # A later song joins it rather than starting another album.
    track!(dir, "#{@folder}/CD3/02.flac", "Cabinet", "Stop", 2, 2010, disc.(3))
    scan!(admin, root)

    assert [%{id: id}] = Repo.all(Release)
    assert id == release.id
    assert Repo.aggregate(Cantella.Catalogue.Track, :count) == 5
  end

  test "albums of one name that clash stay apart", %{admin: admin, dir: dir} do
    track!(dir, "Weezer/Weezer/a.flac", "Weezer", "My Name Is Jonas", 1, 1994)
    track!(dir, "Weezer/Weezer/b.flac", "Weezer", "Don't Let Go", 1, 2001)
    root!(admin, dir)

    assert albums() == [{"Weezer", 1994}, {"Weezer", 2001}]
  end

  test "differing catalogue numbers stay apart", %{admin: admin, dir: dir} do
    track!(dir, "X/Y/a.flac", "Y", "One", 1, 1990, %{CATALOGNUMBER: "A1"})
    track!(dir, "X/Y/b.flac", "Y", "Two", 2, 2000, %{CATALOGNUMBER: "B2"})
    root!(admin, dir)

    assert length(Repo.all(Release)) == 2
  end

  test "separate folders stay apart", %{admin: admin, dir: dir} do
    track!(dir, "X/Y 1990/a.flac", "Y", "One", 1, 1990)
    track!(dir, "X/Y 2000/a.flac", "Y", "Two", 2, 2000)
    root!(admin, dir)

    assert albums() == [{"Y", 1990}, {"Y", 2000}]
  end
end
