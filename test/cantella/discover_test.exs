defmodule Cantella.DiscoverTest do
  # The token is app-wide config, so these run apart from async tests.
  use Cantella.DataCase, async: false

  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures
  import Cantella.DiscogsFixtures

  alias Cantella.{Discover, Library}
  alias Cantella.Acquisition.Wanting
  alias Cantella.Catalogue.Artist
  alias Cantella.Catalogue.ReleaseGroup
  alias Cantella.Discogs.Checklist

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    connect_discogs()
    admin = scope_fixture(:admin)

    {:ok, root} =
      Library.create_storage_root(admin, %{
        name: "Music #{System.unique_integer([:positive])}",
        path: dir
      })

    for n <- [1, 2] do
      audio_file!(Path.join([dir, "blackjazz", "#{n}.flac"]),
        tags: %{
          artist: "Shining",
          album_artist: "Shining",
          album: "Blackjazz",
          discogs: "2131338",
          title: "T#{n}",
          track: n
        },
        seconds: n / 10
      )
    end

    stub_discogs(&answer/1)

    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)
    Oban.drain_queue(queue: :discogs, with_safety: false, with_recursion: true)

    %{editor: scope_fixture(:editor), shining: Repo.get_by!(Artist, name: "Shining")}
  end

  # As if the list was first fetched last week, and a refresh since found these.
  defp appeared!(titles) do
    last_week = DateTime.add(DateTime.utc_now(), -7, :day)

    Repo.update_all(from(g in ReleaseGroup, where: g.listed == true),
      set: [first_seen_at: last_week]
    )

    Repo.update_all(from(g in ReleaseGroup, where: g.listed == true and g.title in ^titles),
      set: [first_seen_at: DateTime.utc_now()]
    )
  end

  defp new_titles(scope) do
    {:ok, found} = Discover.new(scope)

    for %{artist: artist, entries: entries} <- found,
        do: {artist.name, Enum.map(entries, & &1.item.title)}
  end

  test "what turns up within a couple of days of the first listing isn't new", %{
    editor: editor
  } do
    yesterday = DateTime.add(DateTime.utc_now(), -1, :day)

    Repo.update_all(from(g in ReleaseGroup, where: g.listed == true),
      set: [first_seen_at: yesterday]
    )

    # The second source, or the rest of a long first fetch.
    Repo.update_all(from(g in ReleaseGroup, where: g.title == "One One One"),
      set: [first_seen_at: DateTime.utc_now()]
    )

    assert new_titles(editor) == []
  end

  test "what the first fetch found isn't new, nor is it after another refresh", %{
    editor: editor,
    shining: shining
  } do
    assert new_titles(editor) == []

    Checklist.refresh(shining.id)
    assert new_titles(editor) == []
    assert Discover.new_count(editor) == 0
  end

  test "an album a refresh found is new, until it's held", %{editor: editor} do
    appeared!(["One One One", "Blackjazz"])

    # Blackjazz is held, so it isn't news.
    assert new_titles(editor) == [{"Shining", ["One One One"]}]
    assert Discover.new_count(editor) == 1
  end

  test "Seen takes it out of New for that User only", %{editor: editor} do
    appeared!(["One One One", "Animal"])
    {:ok, [%{entries: entries}]} = Discover.new(editor)
    one = Enum.find(entries, &(&1.item.title == "One One One"))

    :ok = Discover.see(editor, one.keys)
    assert [{"Shining", titles}] = new_titles(editor)
    refute "One One One" in titles

    other = scope_fixture(:editor)
    assert [{"Shining", others}] = new_titles(other)
    assert "One One One" in others

    assert {:error, :unauthorized} = Discover.see(scope_fixture(:viewer), one.keys)
  end

  test "Mark all seen clears New", %{editor: editor} do
    appeared!(["One One One", "Animal"])
    :ok = Discover.see_all(editor)
    assert new_titles(editor) == []
  end

  test "Wanting it or marking it Not interested takes it out of New", %{
    editor: editor,
    shining: shining
  } do
    appeared!(["One One One", "Live Blackjazz"])
    {:ok, [%{entries: entries}]} = Discover.new(editor)
    [one, live] = Enum.sort_by(entries, & &1.item.title, :desc)

    {:ok, _} =
      Wanting.want(editor, %{
        artist_id: shining.id,
        source: "discogs",
        item_type: one.item.item_type,
        item_id: one.item.discogs_id,
        title: one.item.title,
        year: one.item.year
      })

    :ok = Checklist.not_interested(editor, {live.item.item_type, live.item.discogs_id}, true)

    assert new_titles(editor) == []
  end

  describe "Gaps" do
    test "lists every artist missing something, with what's missing", %{
      editor: editor,
      shining: shining
    } do
      {:ok, [gap]} = Discover.gaps(editor)
      assert gap.artist.id == shining.id
      assert gap.score == %{owned: 1, collected: 0, total: 7, editions: nil}

      titles = Enum.map(gap.entries, & &1.item.title)
      assert "One One One" in titles
      refute "Blackjazz" in titles
    end

    test "Not interested leaves it out; Wanted says so", %{editor: editor, shining: shining} do
      {:ok, [%{entries: entries}]} = Discover.gaps(editor)
      one = Enum.find(entries, &(&1.item.title == "One One One"))
      live = Enum.find(entries, &(&1.item.title == "Live Blackjazz"))

      {:ok, _} =
        Wanting.want(editor, %{
          artist_id: shining.id,
          source: "discogs",
          item_type: one.item.item_type,
          item_id: one.item.discogs_id,
          title: one.item.title,
          year: one.item.year
        })

      :ok = Checklist.not_interested(editor, {live.item.item_type, live.item.discogs_id}, true)

      {:ok, [%{entries: entries}]} = Discover.gaps(editor)
      assert %{wanted: true} = Enum.find(entries, &(&1.item.title == "One One One"))
      refute Enum.find(entries, &(&1.item.title == "Live Blackjazz"))
    end
  end

  describe "completeness" do
    test "counts studio albums only, with each artist missing some, nearest first", %{
      editor: editor,
      shining: shining
    } do
      {:ok, score} = Discover.completeness(editor)

      # Blackjazz is held; One One One and Animal aren't. Singles and live albums don't count.
      assert %{owned: 1, total: 3} = score
      assert [%{artist: %{id: id}, owned: 1, total: 3}] = score.artists
      assert id == shining.id
    end
  end

  test "Overview's weekly additions count Releases by the week they arrived", %{editor: editor} do
    {:ok, weeks} = Cantella.Catalogue.added_per_week(editor, 12)
    assert length(weeks) == 12
    assert {week, 1} = List.last(weeks)
    assert week == Date.beginning_of_week(Date.utc_today())
  end
end
