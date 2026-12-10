defmodule Cantella.Catalogue.ReleaseMergeTest do
  use Cantella.DataCase, async: true

  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures

  alias Cantella.Library
  alias Cantella.Catalogue.{Release, ReleaseMerge}

  @moduletag :tmp_dir

  @big "a9434806-f96e-4d8a-a947-86d2167c9113"
  @small "868dd794-b2c3-4802-b348-9f9a5bb049ff"

  defp add!(dir, n, title, mbid) do
    audio_file!(Path.join([dir, "Remedy", "#{n}.flac"]),
      tags: %{
        "artist" => "Basement Jaxx",
        "album_artist" => "Basement Jaxx",
        "album" => "Remedy",
        "date" => "1999",
        "track" => to_string(n),
        "title" => title,
        "MUSICBRAINZ_ALBUMID" => mbid
      },
      seconds: 0.1
    )
  end

  test "an album split by two release IDs becomes one Release again", %{tmp_dir: dir} do
    admin = scope_fixture(:admin)

    {:ok, root} =
      Library.create_storage_root(admin, %{
        name: "Music #{System.unique_integer([:positive])}",
        path: dir
      })

    for {n, t} <- [{1, "Rendez-Vu"}, {2, "Yo-Yo"}, {4, "U Can't Stop Me"}],
        do: add!(dir, n, t, @big)

    add!(dir, 3, "Jump 'n Shout", @small)

    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)

    [one, two] = Repo.all(Release) |> Enum.sort_by(& &1.musicbrainz_id)
    assert [%{tracks: n}] = ReleaseMerge.candidates(one)
    assert n in [1, 3]

    editor = scope_fixture(:editor)

    assert {:ok, %{keep: keep, drop: drop, files: 1} = merge} =
             ReleaseMerge.plan(editor, one.id, two.id)

    assert keep.musicbrainz_id == @big and drop.musicbrainz_id == @small

    {:ok, _} = ReleaseMerge.merge(editor, merge)
    Oban.drain_queue(queue: :tags, with_recursion: true)

    assert [only] = Repo.all(Release)
    assert only.id == keep.id

    assert Repo.aggregate(
             from(t in Cantella.Catalogue.Track, where: t.release_id == ^only.id),
             :count
           ) == 4
  end

  test "it can't merge Releases that have no ID to share" do
    editor = scope_fixture(:editor)
    a = Repo.insert!(%Release{title: "X", grouping_key: "tags:a"})
    b = Repo.insert!(%Release{title: "X", grouping_key: "tags:b"})
    assert {:error, :no_id} = ReleaseMerge.plan(editor, a.id, b.id)
  end
end
