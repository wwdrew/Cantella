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

    # Blackjazz's files disagree on the genre and sit in folders the Naming
    # Pattern wouldn't give; Grindstone's agree; Pantera's is someone else's.
    files = [
      {"Shining", "Blackjazz", "rips/bj", 1, "Metal"},
      {"Shining", "Blackjazz", "rips/bj", 2, "Jazz"},
      {"Shining", "Grindstone", "rips/gs", 1, "Jazz"},
      {"Shining", "Grindstone", "rips/gs", 2, "Jazz"},
      {"Pantera", "Cowboys from Hell", "rips/cfh", 1, "Metal"}
    ]

    for {artist, album, folder, n, genre} <- files do
      audio_file!(Path.join([dir, folder, "track#{n}.flac"]),
        tags: %{
          artist: artist,
          album_artist: artist,
          album: album,
          date: "2007",
          genre: genre,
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

  test "each Release with something wrong, its wrong fields and problems together", %{
    shining: shining
  } do
    {:ok, entries} =
      Issues.by_release(scope_fixture(:editor), Issues.artist_release_ids(shining.id))

    assert entries |> Enum.map(& &1.release.title) |> Enum.sort() == ["Blackjazz", "Grindstone"]
    blackjazz = Enum.find(entries, &(&1.release.title == "Blackjazz"))
    grindstone = Enum.find(entries, &(&1.release.title == "Grindstone"))

    # Only the fields that need fixing, never the ones that are fine.
    assert [:genre] == Enum.map(blackjazz.fields, & &1.field)
    assert grindstone.fields == []
    assert [%{count: 2}] = Enum.filter(blackjazz.problems, &(&1.kind == :file_names))
    assert Issues.total(entries) >= 5
  end

  test "issues come in Stages: renaming waits until the tags are done", %{shining: shining} do
    {:ok, entries} =
      Issues.by_release(scope_fixture(:editor), Issues.artist_release_ids(shining.id))

    blackjazz = Enum.find(entries, &(&1.release.title == "Blackjazz"))
    grindstone = Enum.find(entries, &(&1.release.title == "Grindstone"))

    # Blackjazz's genre is a Tags fix, so its file names wait for it.
    assert blackjazz.stage == :tags

    assert %{stage: :finishing, waits_for: :tags} =
             Enum.find(blackjazz.problems, &(&1.kind == :file_names))

    # Grindstone's tags are fine: renaming is what's left, and it's now.
    assert grindstone.stage == :finishing

    assert %{stage: :finishing, waits_for: nil} =
             Enum.find(grindstone.problems, &(&1.kind == :file_names))

    assert Issues.stages() == [:shape, :tags, :finishing]
    assert Issues.stage(:disc_image) == :shape
    assert Issues.stage(:rips) == :shape
    assert Issues.stage(:replaygain) == :finishing
  end

  test "drilling down to one Release lists only its issues", %{shining: shining} do
    blackjazz = Repo.get_by!(Release, title: "Blackjazz", artist_id: shining.id)
    {:ok, [entry]} = Issues.by_release(scope_fixture(:editor), [blackjazz.id])
    assert entry.release.id == blackjazz.id
  end

  test "problems only an Editor can act on aren't shown to Viewers; strangers see nothing", %{
    shining: shining
  } do
    ids = Issues.artist_release_ids(shining.id)
    {:ok, entries} = Issues.by_release(scope_fixture(:viewer), ids)

    refute Enum.any?(entries, fn e ->
             Enum.any?(e.problems, &(&1.kind in [:track_tags, :unlinked, :grouping]))
           end)

    assert {:error, :unauthorized} = Issues.by_release(%Cantella.Accounts.Scope{user: nil}, ids)
  end
end
