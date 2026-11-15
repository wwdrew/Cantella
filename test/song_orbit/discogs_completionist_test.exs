defmodule SongOrbit.Discogs.CompletionistTest do
  # The token is app-wide config, so these run apart from async tests.
  use SongOrbit.DataCase, async: false

  import SongOrbit.AccountsFixtures
  import SongOrbit.AudioFixtures
  import SongOrbit.DiscogsFixtures

  alias SongOrbit.Library
  alias SongOrbit.Catalogue.Artist
  alias SongOrbit.Discogs.{Checklist, Completionist}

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
          {"hwp", "Blackjazz Live at the Heavy Water Plant", %{}}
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

    %{viewer: scope_fixture(:viewer), shining: Repo.get_by!(Artist, name: "Shining")}
  end

  defp drain, do: Oban.drain_queue(queue: :discogs, with_safety: false, with_recursion: true)

  defp entry(checklist, master) do
    checklist.sections
    |> Enum.flat_map(&elem(&1, 1))
    |> Enum.find(&(&1.item.discogs_id == master))
  end

  test "off unless set: no versions are fetched or listed", %{viewer: viewer, shining: shining} do
    refute_received {:discogs, "/masters/" <> _}
    checklist = Checklist.checklist(viewer, shining.id)
    assert checklist.score.editions == nil
    assert %{tracked: false, versions: nil} = entry(checklist, "227594")
  end

  test "a Completionist owns an edition only through an exact link", %{
    viewer: viewer,
    shining: shining
  } do
    :ok = Completionist.set(viewer, :library, nil, true)
    drain()
    assert_received {:discogs, "/masters/227594/versions"}

    checklist = Checklist.checklist(viewer, shining.id)
    blackjazz = entry(checklist, "227594")

    # The bootleg left out; the linked CD owned, the promo and Russian pressing missing.
    assert Enum.map(blackjazz.versions, &{&1.version.discogs_id, &1.owned != []}) == [
             {"2131338", true},
             {"3308196", false},
             {"2494167", false}
           ]

    assert blackjazz.edition_score == %{owned: 1, total: 3}

    # Owned by title, but linked to no version: which one is it?
    hwp = entry(checklist, "504")
    assert [%{title: "Blackjazz Live at the Heavy Water Plant"}] = hwp.unsure

    # Blackjazz's three and One One One's two.
    assert %{owned: 1, total: 5} = checklist.score.editions

    # Another User isn't a Completionist.
    assert Checklist.checklist(scope_fixture(:editor), shining.id).score.editions == nil

    # Not interested in the promo.
    :ok = Checklist.not_interested(viewer, {"release", "3308196"}, true)

    assert entry(Checklist.checklist(viewer, shining.id), "227594").edition_score == %{
             owned: 1,
             total: 2
           }
  end

  test "the most specific setting wins", %{viewer: viewer, shining: shining} do
    :ok = Completionist.set(viewer, :library, nil, true)
    :ok = Completionist.set(viewer, :artist, shining.id, :off)
    refute entry(Checklist.checklist(viewer, shining.id), "227594").tracked

    :ok = Completionist.set(viewer, :master, "227594", :on)
    checklist = Checklist.checklist(viewer, shining.id)
    assert entry(checklist, "227594").tracked
    refute entry(checklist, "500").tracked
    assert entry(checklist, "227594").completionist == :on
    assert checklist.completionist == :off

    :ok = Completionist.set(viewer, :artist, shining.id, :inherit)
    assert Checklist.checklist(viewer, shining.id).completionist == :inherit
  end
end
