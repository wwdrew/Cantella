defmodule Cantella.IssuesTest do
  use Cantella.DataCase, async: true

  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures

  alias Cantella.{Issues, Library}
  alias Cantella.Catalogue.{Artist, Release}

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    admin = scope_fixture(:admin)
    {:ok, root} = Library.create_storage_root(admin, %{name: "Music", path: dir})

    # Two Shining albums in folders the Naming Pattern wouldn't give, and
    # one by Pantera, whose issues an Artist's list for Shining never shows.
    for {artist, album, folder} <- [
          {"Shining", "Blackjazz", "rips/bj"},
          {"Shining", "Grindstone", "rips/gs"},
          {"Pantera", "Cowboys from Hell", "rips/cfh"}
        ],
        n <- [1, 2] do
      audio_file!(Path.join([dir, folder, "track#{n}.flac"]),
        tags: %{
          artist: artist,
          album_artist: artist,
          album: album,
          date: "2010",
          title: "T#{n}",
          track: n
        },
        seconds: 0.1 * n
      )
    end

    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)

    %{shining: Repo.get_by!(Artist, name: "Shining")}
  end

  test "an Artist's list covers their Releases, kind by kind", %{shining: shining} do
    ids = Issues.artist_release_ids(shining.id)
    assert length(ids) == 2

    {:ok, issues} = Issues.for_releases(scope_fixture(:editor), ids)
    names = Enum.find(issues, &(&1.kind == :file_names))

    assert names.count == 4

    assert names.releases |> Enum.map(& &1.release.title) |> Enum.sort() == [
             "Blackjazz",
             "Grindstone"
           ]

    assert Enum.all?(names.releases, &(&1.count == 2))
    assert Issues.total(issues) >= 4
  end

  test "drilling down to one Release lists only its issues", %{shining: shining} do
    blackjazz = Repo.get_by!(Release, title: "Blackjazz", artist_id: shining.id)
    {:ok, issues} = Issues.for_releases(scope_fixture(:editor), [blackjazz.id])

    names = Enum.find(issues, &(&1.kind == :file_names))
    assert [%{release: %{title: "Blackjazz"}, count: 2}] = names.releases
  end

  test "kinds only an Editor can act on aren't shown to Viewers; strangers see nothing", %{
    shining: shining
  } do
    ids = Issues.artist_release_ids(shining.id)
    {:ok, issues} = Issues.for_releases(scope_fixture(:viewer), ids)

    refute Enum.any?(issues, &(&1.kind in [:tag_gaps, :tag_differences, :unlinked, :grouping]))
    assert Enum.any?(issues, &(&1.kind == :file_names))

    assert {:error, :unauthorized} =
             Issues.for_releases(%Cantella.Accounts.Scope{user: nil}, ids)
  end
end
