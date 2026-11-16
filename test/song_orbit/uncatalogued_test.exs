defmodule SongOrbit.UncataloguedTest do
  # Tokens and contacts are app-wide config, so these run apart from async tests.
  use SongOrbit.DataCase, async: false

  import SongOrbit.AccountsFixtures
  import SongOrbit.AudioFixtures
  import SongOrbit.DiscogsFixtures
  import SongOrbit.MusicBrainzFixtures

  alias SongOrbit.{Discogs, Editions, Library, MusicBrainz}
  alias SongOrbit.Catalogue.{Artist, Release, Uncatalogued}
  alias SongOrbit.Discogs.Checklist

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    connect_discogs()
    stub_discogs()
    connect_musicbrainz()
    stub_musicbrainz()
    Req.Test.stub(SongOrbit.Artwork.Client, &Plug.Conn.send_resp(&1, 404, "Not Found"))

    admin = scope_fixture(:admin)

    {:ok, root} =
      Library.create_storage_root(admin, %{
        name: "Music #{System.unique_integer([:positive])}",
        path: dir
      })

    albums = [
      {"Blackjazz",
       %{
         "album" => "Blackjazz",
         "date" => "2010",
         "DISCOGS" => "2131338",
         "MUSICBRAINZ_ALBUMID" => blackjazz_cd(),
         "MUSICBRAINZ_ALBUMARTISTID" => shining()
       }},
      {"Grindstone (Custom Remaster)", %{"album" => "Grindstone", "date" => "2007"}},
      {"Live", %{"album" => "Live in Oslo", "date" => "2012", "RELEASESTATUS" => "bootleg"}}
    ]

    for {{folder, tags}, i} <- Enum.with_index(albums), n <- [1, 2] do
      audio_file!(Path.join([dir, folder, "#{n}.flac"]),
        tags:
          Map.merge(
            %{
              "artist" => "Shining",
              "album_artist" => "Shining",
              "title" => "T#{n}",
              "track" => "#{n}"
            },
            tags
          ),
        seconds: i + n / 10
      )
    end

    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)
    drain()
    %{editor: scope_fixture(:editor)}
  end

  defp drain do
    for _ <- 1..3 do
      Oban.drain_queue(queue: :musicbrainz, with_safety: false, with_recursion: true)
      Oban.drain_queue(queue: :discogs, with_safety: false, with_recursion: true)
    end
  end

  defp release(title), do: Repo.get_by!(Release, title: title)

  test "a hint from its folder name or a bootleg tag, until dismissed", %{editor: editor} do
    assert {"custom_remaster", "its folder says so"} = Uncatalogued.hint(release("Grindstone"))

    assert {"bootleg", "its files' release status says bootleg"} =
             Uncatalogued.hint(release("Live in Oslo"))

    refute Uncatalogued.hint(release("Blackjazz"))

    :ok = Uncatalogued.dismiss_hint(editor, release("Live in Oslo").id)
    refute Uncatalogued.hint(release("Live in Oslo"))
  end

  test "marked, its edition links and searches go and stay gone until unmarked", %{editor: editor} do
    blackjazz = release("Blackjazz")
    assert Discogs.linked("release", blackjazz.id)
    assert MusicBrainz.linked("release", blackjazz.id)

    assert {:error, :unauthorized} =
             Uncatalogued.mark(scope_fixture(:viewer), blackjazz.id, "custom_remaster")

    assert {:error, :invalid} = Uncatalogued.mark(editor, blackjazz.id, "nonsense")

    :ok =
      Uncatalogued.mark(editor, blackjazz.id, "custom_remaster", "  Remastered by a fan, 2019 ")

    blackjazz = release("Blackjazz")

    assert %{uncatalogued_kind: "custom_remaster", uncatalogued_note: "Remastered by a fan, 2019"} =
             blackjazz

    refute Discogs.linked("release", blackjazz.id)
    refute MusicBrainz.linked("release", blackjazz.id)

    # Sweeps don't link it again from its tags, nor search for it.
    SongOrbit.Discogs.after_cataloguing()
    SongOrbit.MusicBrainz.after_cataloguing()
    drain()
    refute Discogs.linked("release", blackjazz.id)
    refute MusicBrainz.linked("release", blackjazz.id)
    refute Editions.search_for(blackjazz.id, "discogs")
    refute Enum.any?(Editions.attention("musicbrainz"), &(&1.id == blackjazz.id))

    :ok = Uncatalogued.unmark(editor, blackjazz.id)
    drain()
    assert Discogs.linked("release", blackjazz.id)
    assert %{uncatalogued_kind: nil} = release("Blackjazz")
  end

  test "on the checklist it's shown with its album, never counted", %{editor: editor} do
    viewer = scope_fixture(:viewer)
    shining = Repo.get_by!(Artist, name: "Shining")

    entry = fn ->
      Checklist.checklist(viewer, shining.id).sections
      |> Enum.flat_map(&elem(&1, 1))
      |> Enum.find(&(&1.item.title == "Blackjazz"))
    end

    score = fn -> Checklist.checklist(viewer, shining.id).score.owned end

    assert %{owned: [_], uncatalogued: []} = entry.()
    before = score.()

    :ok = Uncatalogued.mark(editor, release("Blackjazz").id, "custom_remaster")
    assert %{owned: [], uncatalogued: [%Release{title: "Blackjazz"}]} = entry.()
    assert score.() == before - 1

    refute Enum.any?(
             Checklist.checklist(viewer, shining.id).unmatched,
             &(&1.title == "Blackjazz")
           )
  end
end
