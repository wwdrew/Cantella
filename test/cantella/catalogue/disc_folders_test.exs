defmodule Cantella.Catalogue.DiscFoldersTest do
  use Cantella.DataCase, async: false

  import Cantella.AudioFixtures

  alias Cantella.{Library, Repo}
  alias Cantella.Catalogue.Release

  @moduletag :tmp_dir

  test "discs in folders named (CD1), (CD2) are one album, not editions", %{tmp_dir: dir} do
    scope = Cantella.AccountsFixtures.scope_fixture(:admin)
    {:ok, root} = Library.create_storage_root(scope, %{name: "Music", path: dir})

    for disc <- 1..2 do
      audio_file!(Path.join([dir, "Talk", "Talk (CD#{disc})", "01.flac"]),
        tags: %{
          artist: "Speaker",
          album: "Talk",
          title: "Part #{disc}",
          track: 1,
          disc: disc,
          date: "2007"
        }
      )
    end

    {:ok, _} = Library.start_scan(scope, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)

    assert [%Release{title: "Talk", catalog_number: nil}] = Repo.all(Release)
  end

  test "discs in one folder with a catalogue number each are one album", %{tmp_dir: dir} do
    scope = Cantella.AccountsFixtures.scope_fixture(:admin)
    {:ok, root} = Library.create_storage_root(scope, %{name: "Music", path: dir})

    for {disc, catno} <- [{1, "PHCD-29"}, {2, "PHCD-29X"}], track <- 1..2 do
      audio_file!(Path.join([dir, "Def FX", "Baptism", "0#{disc} 0#{track}.flac"]),
        tags: %{
          artist: "Def FX",
          album: "Baptism",
          title: "Disc #{disc} track #{track}",
          track: track,
          disc: disc,
          date: "1993",
          catalognumber: catno
        }
      )
    end

    {:ok, _} = Library.start_scan(scope, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)

    assert [%Release{title: "Baptism", catalog_number: "PHCD-29"}] = Repo.all(Release)
  end
end
