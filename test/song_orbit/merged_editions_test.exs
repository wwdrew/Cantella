defmodule SongOrbit.MergedEditionsTest do
  # Tokens and contacts are app-wide config, so these run apart from async tests.
  use SongOrbit.DataCase, async: false

  import SongOrbit.AccountsFixtures
  import SongOrbit.AudioFixtures
  import SongOrbit.DiscogsFixtures
  import SongOrbit.MusicBrainzFixtures

  alias SongOrbit.Library
  alias SongOrbit.Catalogue.Artist
  alias SongOrbit.Discogs.{Checklist, Completionist}

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    connect_discogs()
    stub_discogs()
    connect_musicbrainz()
    stub_musicbrainz()
    admin = scope_fixture(:admin)

    {:ok, root} =
      Library.create_storage_root(admin, %{
        name: "Music #{System.unique_integer([:positive])}",
        path: dir
      })

    for {{folder, tags}, i} <-
          Enum.with_index([
            # The CD, linked on both sides from its tags.
            {"cd",
             %{
               "album" => "Blackjazz",
               "date" => "2010",
               "DISCOGS" => "2131338",
               "MUSICBRAINZ_ALBUMID" => blackjazz_cd(),
               "MUSICBRAINZ_ALBUMARTISTID" => shining()
             }},
            # The web download, linked on MusicBrainz alone.
            {"web",
             %{"album" => "Blackjazz", "date" => "2024", "MUSICBRAINZ_ALBUMID" => blackjazz_web()}}
          ]),
        n <- [1, 2] do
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

    %{viewer: scope_fixture(:viewer), shining: Repo.get_by!(Artist, name: "Shining")}
  end

  defp drain do
    for _ <- 1..3 do
      Oban.drain_queue(queue: :musicbrainz, with_safety: false, with_recursion: true)
      Oban.drain_queue(queue: :discogs, with_safety: false, with_recursion: true)
    end
  end

  defp blackjazz(viewer, shining) do
    Checklist.checklist(viewer, shining.id).sections
    |> Enum.flat_map(&elem(&1, 1))
    |> Enum.find(&(&1.item.discogs_id == "227594"))
  end

  test "an album's editions from both lists, each counted once, owned through either", %{
    viewer: viewer,
    shining: shining
  } do
    :ok = Completionist.set(viewer, :library, "", true)
    drain()

    album = blackjazz(viewer, shining)

    rows =
      for row <- album.versions,
          do: {row.dom, row.sources, row.owned != []}

    assert rows == [
             # Joined by MusicBrainz's link.
             {"2131338", ["discogs", "musicbrainz"], true},
             {"3308196", ["discogs"], false},
             # Joined by catalogue number and country.
             {"2494167", ["discogs", "musicbrainz"], false},
             {"mb-1cfdc58a-6ca9-4d41-953e-6aef88ff314a", ["musicbrainz"], false},
             # Owned through its MusicBrainz link alone.
             {"mb-#{blackjazz_web()}", ["musicbrainz"], true}
           ]

    assert %{owned: 2, total: 5} = album.edition_score
    assert album.unsure == []
    assert Enum.find(album.versions, &(&1.dom == "3308196")).only == "discogs"

    # Not interested in a MusicBrainz-only edition.
    :ok =
      Checklist.not_interested(
        viewer,
        {"mb-release", "1cfdc58a-6ca9-4d41-953e-6aef88ff314a"},
        true
      )

    assert %{owned: 2, total: 4} = blackjazz(viewer, shining).edition_score
  end

  test "editions are fetched only for albums someone tracks", %{viewer: viewer, shining: shining} do
    assert %{tracked: false, versions: nil} = blackjazz(viewer, shining)
    assert Checklist.tracked_release_groups() == []

    :ok = Completionist.set(viewer, :master, "227594", :on)
    assert Checklist.tracked_release_groups() == ["cd5183e5-d9b2-44f2-8a66-63a20c08614c"]
  end
end
