defmodule Cantella.Catalogue.TitleClashReleaseTest do
  use CantellaWeb.ConnCase, async: true

  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures

  alias Cantella.{Issues, Library, Repo}
  alias Cantella.Catalogue.{Release, TitleClash}

  @moduletag :tmp_dir

  test "a title tag that names another song than its file is found and shown as an issue", %{
    tmp_dir: dir
  } do
    admin = scope_fixture(:admin)

    {:ok, root} =
      Library.create_storage_root(admin, %{
        name: "Music #{System.unique_integer([:positive])}",
        path: dir
      })

    tags = fn title, track ->
      %{
        "album" => "Dos Dedos",
        "album_artist" => "PWEI",
        "artist" => "PWEI",
        "genre" => "Rock",
        "date" => "1994",
        "title" => title,
        "track" => track
      }
    end

    audio_file!(Path.join([dir, "Dos Dedos", "12 C.P.I. #2.flac"]),
      tags: tags.("C.P.I. #2", "12"),
      seconds: 0.1
    )

    audio_file!(Path.join([dir, "Dos Dedos", "13 Ich Bin Ein Auslander (Die Krupps Mix).flac"]),
      tags: tags.("C.P.I. #2", "13"),
      seconds: 0.2
    )

    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)

    release = Repo.get_by!(Release, title: "Dos Dedos")

    assert [%{title: "C.P.I. #2", name: "Ich Bin Ein Auslander (Die Krupps Mix)"}] =
             TitleClash.for_release(release.id)

    {:ok, [entry]} = Issues.by_release(admin, [release.id])
    assert Enum.any?(entry.problems, &(&1.kind == :title_clash and &1.count == 1))
  end
end
