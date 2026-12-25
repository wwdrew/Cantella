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
end
