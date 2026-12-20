defmodule Cantella.Catalogue.DiscSetTest do
  @moduledoc """
  Two discs in one album folder, the second tagged with its own album name
  and no MusicBrainz ID, are one Release (Absolute Dissent + Respect).
  """
  use Cantella.DataCase, async: true

  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures

  alias Cantella.Library
  alias Cantella.Catalogue.Release

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    admin = scope_fixture(:admin)

    {:ok, root} =
      Library.create_storage_root(admin, %{
        name: "Music #{System.unique_integer([:positive])}",
        path: dir
      })

    %{admin: admin, root: root, dir: dir}
  end

  defp disc!(dir, folder, disc, album, extra) do
    audio_file!(Path.join([dir, folder, "#{disc}-#{System.unique_integer([:positive])}.flac"]),
      tags:
        Map.merge(
          %{
            "artist" => "Killing Joke",
            "album_artist" => "Killing Joke",
            "album" => album,
            "date" => "2010",
            "disc" => to_string(disc),
            "track" => "1",
            "title" => "Track #{disc}"
          },
          extra
        ),
      seconds: 0.1
    )
  end

  defp scan!(admin, root) do
    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)
  end

  test "a second disc with its own album name joins the first in the same folder",
       %{admin: admin, root: root, dir: dir} do
    folder = "Killing Joke/Absolute Dissent (0602527366425)"

    disc!(dir, folder, 1, "Absolute Dissent (0602527366425)", %{
      "MUSICBRAINZ_ALBUMID" => "6ad7ea05-a1bb-4e95-993e-8e18d101c90d"
    })

    disc!(dir, folder, 2, "Absolute Respect", %{})
    scan!(admin, root)

    assert [%Release{title: "Absolute Dissent", catalog_number: "0602527366425"} = release] =
             Repo.all(Release)

    assert Repo.aggregate(
             from(t in Cantella.Catalogue.Track, where: t.release_id == ^release.id),
             :count
           ) == 2
  end

  test "differently named discs in a folder with no catalogue number stay apart",
       %{admin: admin, root: root, dir: dir} do
    folder = "Killing Joke/Some Folder"
    disc!(dir, folder, 1, "One", %{})
    disc!(dir, folder, 2, "Two", %{})
    scan!(admin, root)

    assert length(Repo.all(Release)) == 2
  end

  test "two editions sharing one MusicBrainz ID stay two releases, bonus disc with its own",
       %{admin: admin, root: root, dir: dir} do
    mbid = "660f35b6-9ab5-3cda-a8c8-163df61a9a3e"
    single = "Shihad/The General Electric (3984296842)"
    double = "Shihad/The General Electric (8573-85505-2)"

    disc!(dir, single, 1, "The General Electric", %{"MUSICBRAINZ_ALBUMID" => mbid})
    disc!(dir, double, 1, "The General Electric", %{"MUSICBRAINZ_ALBUMID" => mbid})
    disc!(dir, double, 2, "Big Day Out 2000 Bootleg", %{})
    scan!(admin, root)

    releases = Repo.all(from r in Release, order_by: r.catalog_number)
    assert [%{catalog_number: "3984296842"}, %{catalog_number: "8573-85505-2"} = two] = releases

    assert Repo.aggregate(
             from(t in Cantella.Catalogue.Track, where: t.release_id == ^two.id),
             :count
           ) == 2
  end

  test "folder names that swap a slash or drop a question mark still give their catalogue number",
       %{admin: admin, root: root, dir: dir} do
    disc!(dir, "Singles/R.S.V.P. ／ Familus (d11594)", 1, "R.S.V.P. / Familus", %{})
    disc!(dir, "Singles/R.S.V.P. ／ Familus (infect 1cdx)", 1, "R.S.V.P. / Familus", %{})
    scan!(admin, root)

    assert [{"d11594", _}, {"infect 1cdx", _}] =
             Repo.all(
               from r in Release, select: {r.catalog_number, r.id}, order_by: r.catalog_number
             )
  end

  test "differently named albums that both claim disc 1 stay apart",
       %{admin: admin, root: root, dir: dir} do
    folder = "Killing Joke/Mixed"
    disc!(dir, folder, 1, "One", %{})
    disc!(dir, folder, 1, "Two", %{})
    scan!(admin, root)

    assert length(Repo.all(Release)) == 2
  end
end
