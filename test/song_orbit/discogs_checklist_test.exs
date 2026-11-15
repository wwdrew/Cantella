defmodule SongOrbit.Discogs.ChecklistTest do
  # The token is app-wide config, so these run apart from async tests.
  use SongOrbit.DataCase, async: false

  import SongOrbit.AccountsFixtures
  import SongOrbit.AudioFixtures
  import SongOrbit.DiscogsFixtures

  alias SongOrbit.{Discogs, Library}
  alias SongOrbit.Catalogue.{Artist, Release}
  alias SongOrbit.Discogs.Checklist

  use Oban.Testing, repo: SongOrbit.Repo

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    connect_discogs()
    admin = scope_fixture(:admin)

    {:ok, root} =
      Library.create_storage_root(admin, %{
        name: "Music #{System.unique_integer([:positive])}",
        path: dir
      })

    shining = %{artist: "Shining", album_artist: "Shining"}

    for {folder, album, extra} <- [
          {"blackjazz", "Blackjazz", %{discogs: "2131338"}},
          {"hwp", "Blackjazz Live at the Heavy Water Plant", %{}},
          {"animal", "Animal", %{}},
          {"london", "2011-11-10 London", %{}}
        ],
        n <- [1, 2] do
      audio_file!(Path.join([dir, folder, "#{n}.flac"]),
        tags: shining |> Map.merge(extra) |> Map.merge(%{album: album, title: "T#{n}", track: n}),
        seconds: n / 10
      )
    end

    me = self()

    stub_discogs(fn conn ->
      send(me, {:discogs, conn.request_path})
      answer(conn)
    end)

    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)
    Oban.drain_queue(queue: :discogs, with_safety: false, with_recursion: true)

    %{editor: scope_fixture(:editor), shining: Repo.get_by!(Artist, name: "Shining")}
  end

  defp release(title), do: Repo.get_by!(Release, title: title)

  defp titles(checklist) do
    for {kind, entries} <- checklist.sections,
        do: {kind, Enum.map(entries, &{&1.item.title, Enum.map(&1.owned, fn r -> r.title end)})}
  end

  test "lists every official item by kind, and what's owned", %{editor: editor, shining: shining} do
    checklist = Checklist.checklist(editor, shining.id)

    # Main credits only; the unofficial Live In Oslo left out.
    assert titles(checklist) == [
             album: [
               {"Blackjazz", ["Blackjazz"]},
               {"One One One", []},
               {"Animal", []}
             ],
             single: [{"House Of Control", []}, {"Animal", []}],
             live: [
               {"Live Blackjazz", []},
               {"Blackjazz Live At The Heavy Water Plant",
                ["Blackjazz Live at the Heavy Water Plant"]}
             ]
           ]

    # Blackjazz by its tag-linked release's Master, Heavy Water Plant by title.
    # Two Animals, and no London show: unmatched, not guessed.
    assert checklist.score == %{owned: 2, total: 7}

    assert Enum.map(checklist.unmatched, & &1.title) |> Enum.sort() == [
             "2011-11-10 London",
             "Animal"
           ]

    assert checklist.discography.refreshed_at
  end

  test "Match to… and Not on Discogs are remembered", %{editor: editor, shining: shining} do
    :ok = Checklist.match(editor, release("Animal").id, {"master", "501"})
    :ok = Checklist.match(editor, release("2011-11-10 London").id, nil)

    checklist = Checklist.checklist(editor, shining.id)
    assert checklist.unmatched == []
    assert checklist.score == %{owned: 3, total: 7}

    assert {:error, :unauthorized} =
             Checklist.match(scope_fixture(:viewer), release("Animal").id, nil)
  end

  test "an edition with no owner of its own takes its Release Group's", %{
    editor: editor,
    shining: shining
  } do
    :ok =
      SongOrbit.Catalogue.Grouping.same_album(
        editor,
        release("2011-11-10 London").id,
        release("Blackjazz").id
      )

    checklist = Checklist.checklist(editor, shining.id)
    assert Enum.map(checklist.unmatched, & &1.title) == ["Animal"]
    assert checklist.score == %{owned: 2, total: 7}
  end

  test "Not interested is each User's own", %{editor: editor, shining: shining} do
    viewer = scope_fixture(:viewer)
    :ok = Checklist.not_interested(viewer, {"release", "21578791"}, true)

    assert %{owned: 2, total: 6} = Checklist.checklist(viewer, shining.id).score
    assert %{owned: 2, total: 7} = Checklist.checklist(editor, shining.id).score

    :ok = Checklist.not_interested(viewer, {"release", "21578791"}, false)
    assert %{owned: 2, total: 7} = Checklist.checklist(viewer, shining.id).score
  end

  test "a refresh only asks about new Masters", %{editor: editor, shining: shining} do
    assert_received {:discogs, "/releases/5001"}
    flush()

    :ok = Checklist.refresh_now(editor, shining.id)
    Oban.drain_queue(queue: :discogs, with_safety: false)

    assert_received {:discogs, "/artists/272635/releases"}
    refute_received {:discogs, "/releases/" <> _}
    assert {:error, :unauthorized} = Checklist.refresh_now(scope_fixture(:viewer), shining.id)
  end

  test "linked over a week ago, it's refreshed", %{shining: shining} do
    Repo.update_all(Discogs.Discography,
      set: [refreshed_at: DateTime.add(DateTime.utc_now(), -8, :day)]
    )

    Discogs.perform(%{"task" => "refresh_due"})
    assert [%{args: %{"artist_id" => id}}] = all_enqueued(worker: Discogs.Worker)
    assert id == shining.id
  end

  test "an unlinked Artist has no checklist", %{editor: editor, shining: shining} do
    :ok = Discogs.unlink(editor, Discogs.linked("artist", shining.id).id)
    assert Checklist.checklist(editor, shining.id) == nil
  end

  test "kinds come from formats, and live from the title" do
    assert Checklist.kind(["CD", "Album"], "Blackjazz") == {:album, true}
    assert Checklist.kind(["File", "EP"], "Without You EP") == {:ep, true}
    assert Checklist.kind(["CDr", "Single", "Promo"], "House Of Control") == {:single, true}
    assert Checklist.kind(["CD", "Album"], "Live Blackjazz") == {:live, true}
    assert Checklist.kind(["CD", "Compilation"], "Live Hits") == {:compilation, true}
    assert Checklist.kind(["File", "WAV"], "What A Wonderful World") == {:other, true}
    assert Checklist.kind(["CD", "Unofficial Release"], "Live In Oslo") == {:live, false}
  end

  defp flush do
    receive do
      {:discogs, _} -> flush()
    after
      0 -> :ok
    end
  end
end
