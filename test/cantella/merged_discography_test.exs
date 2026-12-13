defmodule Cantella.MergedDiscographyTest do
  # Tokens and contacts are app-wide config, so these run apart from async tests.
  use Cantella.DataCase, async: false

  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures
  import Cantella.DiscogsFixtures
  import Cantella.MusicBrainzFixtures

  alias Cantella.{Discogs, ExternalLink, Library, MusicBrainz}
  alias Cantella.Catalogue.{Artist, Release}
  alias Cantella.Discogs.Checklist

  @moduletag :tmp_dir

  defp scan!(dir, albums) do
    admin = scope_fixture(:admin)

    {:ok, root} =
      Library.create_storage_root(admin, %{
        name: "Music #{System.unique_integer([:positive])}",
        path: dir
      })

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
  end

  defp drain do
    for _ <- 1..3 do
      Oban.drain_queue(queue: :musicbrainz, with_safety: false, with_recursion: true)
      Oban.drain_queue(queue: :discogs, with_safety: false, with_recursion: true)
    end
  end

  defp entries(checklist), do: Enum.flat_map(checklist.sections, &elem(&1, 1))

  defp entry(checklist, title),
    do: Enum.find(entries(checklist), &(&1.item.title == title))

  defp artist, do: Repo.get_by!(Artist, name: "Shining")

  @albums [
    {"blackjazz",
     %{
       "album" => "Blackjazz",
       "date" => "2010",
       "MUSICBRAINZ_ALBUMARTISTID" => Cantella.MusicBrainzFixtures.shining()
     }},
    {"hwp", %{"album" => "Blackjazz Live at the Heavy Water Plant", "date" => "2024"}}
  ]

  test "with MusicBrainz alone, an Artist not on Discogs still gets a checklist", %{tmp_dir: dir} do
    connect_musicbrainz()
    stub_musicbrainz()
    scan!(dir, @albums)

    list = Checklist.checklist(scope_fixture(:viewer), artist().id)
    assert list.sources == ["musicbrainz"]

    assert %{item: %{item_type: "release-group"}, only: nil, owned: [_]} =
             entry(list, "Blackjazz")

    assert %{owned: [%Release{title: "Blackjazz Live at the Heavy Water Plant"}]} =
             entry(list, "Blackjazz Live at the Heavy Water Plant")

    assert %{kind: :live} = entry(list, "Live Blackjazz").item
    assert list.score == %{owned: 2, collected: 0, total: 5, editions: nil}
  end

  test "what the library comes to hold leaves Wanted without a Download", %{tmp_dir: dir} do
    connect_musicbrainz()
    stub_musicbrainz()
    scan!(dir, @albums)
    editor = scope_fixture(:editor)
    list = Checklist.checklist(editor, artist().id)

    # As if Wanted before the files arrived, or before they were matched.
    for title <- ["Blackjazz", "Live Blackjazz"], %{item: item} = entry(list, title) do
      {:ok, _} =
        Cantella.Acquisition.Wanting.want(editor, %{
          artist_id: artist().id,
          source: "musicbrainz",
          item_type: item.item_type,
          item_id: item.discogs_id,
          title: title
        })
    end

    # A Download waiting for an Editor doesn't keep a held album listed.
    wanted = Repo.get_by!(Cantella.Acquisition.Wanted, title: "Blackjazz")

    Repo.insert!(%Cantella.Acquisition.Download{
      wanted_id: wanted.id,
      artist_id: artist().id,
      title: "Blackjazz [FLAC]",
      client_ref: "waiting-1",
      protocol: "torrent",
      status: :waiting
    })

    :ok = Cantella.Acquisition.Wanting.settle()

    assert {:ok, [%{title: "Live Blackjazz"}]} = Cantella.Acquisition.Wanting.missing(editor)
  end

  test "with both, an album both list is one entry, and the others say which list has them", %{
    tmp_dir: dir
  } do
    connect_discogs()
    stub_discogs()
    connect_musicbrainz()
    stub_musicbrainz()
    scan!(dir, @albums)

    # Linked on MusicBrainz from the tags, then on Discogs through MusicBrainz's link.
    assert %ExternalLink{external_id: "272635", origin: :crossed} =
             Discogs.linked("artist", artist().id)

    viewer = scope_fixture(:viewer)
    list = Checklist.checklist(viewer, artist().id)
    assert list.sources == ["discogs", "musicbrainz"]

    assert %{
             item: %{item_type: "master", discogs_id: "227594"},
             sources: ["discogs", "musicbrainz"],
             only: nil
           } =
             entry(list, "Blackjazz")

    assert [_] = Enum.filter(entries(list), &(&1.item.title in ["Blackjazz"]))
    # MusicBrainz links Live Blackjazz to no Master; the title and year join it.
    assert %{sources: ["discogs", "musicbrainz"], only: nil} = entry(list, "Live Blackjazz")
    assert %{only: "musicbrainz"} = entry(list, "Where the Ragged People Go")
    assert %{only: "discogs"} = entry(list, "House Of Control")

    # Not interested in a MusicBrainz-only entry.
    ragged = entry(list, "Where the Ragged People Go")
    :ok = Checklist.not_interested(viewer, {"release-group", ragged.item.discogs_id}, true)

    assert %{not_interested: true} =
             entry(Checklist.checklist(viewer, artist().id), "Where the Ragged People Go")
  end

  test "a Discogs release without a Master joins the MusicBrainz release group of the same title and year" do
    # KGC's Dirty Bomb: Discogs never made a Master, MusicBrainz has no Master
    # link; title and year must still make one checklist entry.
    artist =
      Repo.insert!(%Artist{name: "KGC", name_key: "kgc"})

    for {source, id} <- [{"discogs", "691121"}, {"musicbrainz", "8fc609aa-kgc"}] do
      Repo.insert!(%ExternalLink{
        subject_type: "artist",
        subject_id: artist.id,
        source: source,
        external_id: id,
        name: "KGC",
        status: :linked,
        origin: :added
      })
    end

    Repo.insert!(%Discogs.Discography{
      artist_id: artist.id,
      discogs_artist_id: "691121",
      refreshed_at: DateTime.utc_now()
    })

    Repo.insert!(%MusicBrainz.Discography{
      artist_id: artist.id,
      musicbrainz_artist_id: "8fc609aa-kgc",
      refreshed_at: DateTime.utc_now()
    })

    now = DateTime.utc_now()

    :ok =
      Cantella.Catalogue.Discographies.rebuild(artist.id,
        discogs: [
          %Discogs.Item{
            item_type: "release",
            discogs_id: "853831",
            title: "Dirty Bomb",
            year: 2006,
            kind: :album,
            official: true,
            inserted_at: now
          }
        ],
        musicbrainz: [
          %{
            mbid: "336c2772-dirty-bomb",
            title: "Dirty Bomb",
            year: 2006,
            kind: :album,
            discogs_master_id: nil,
            inserted_at: now
          }
        ]
      )

    list = Checklist.checklist(scope_fixture(:viewer), artist.id)
    assert [_] = Enum.filter(entries(list), &(&1.item.title == "Dirty Bomb"))

    assert %{
             item: %{item_type: "release", discogs_id: "853831"},
             sources: ["discogs", "musicbrainz"],
             only: nil
           } = entry(list, "Dirty Bomb")

    assert Cantella.Discover.album_score(list) == %{owned: 0, total: 1}
  end

  test "an Artist linked on Discogs links on MusicBrainz through it", %{tmp_dir: dir} do
    connect_discogs()
    stub_discogs()
    connect_musicbrainz()
    stub_musicbrainz()

    scan!(dir, [
      {"blackjazz", %{"album" => "Blackjazz", "date" => "2010", "DISCOGS" => "2131338"}}
    ])

    assert %ExternalLink{origin: :tags} = Discogs.linked("artist", artist().id)

    assert %ExternalLink{origin: :crossed, name: "Shining"} =
             MusicBrainz.linked("artist", artist().id)

    # Looked at once: unlinking doesn't bring it back.
    link = MusicBrainz.linked("artist", artist().id)
    :ok = MusicBrainz.unlink(scope_fixture(:editor), link.id)
    MusicBrainz.Discographies.queue_due()
    drain()
    refute MusicBrainz.linked("artist", artist().id)
  end

  test "an album Wanted before the other source's Discography arrived stays Wanted once", %{
    tmp_dir: dir
  } do
    # MusicBrainz's Discography first, and every missing album Wanted.
    connect_musicbrainz()
    stub_musicbrainz()
    scan!(dir, @albums)
    editor = scope_fixture(:editor)
    :ok = Cantella.Acquisition.Wanting.set_artist(editor, artist().id, %{"wanted_mode" => "all"})
    before = Repo.all(Cantella.Acquisition.Wanted)
    assert before != []

    # Then Discogs': albums both list become one entry under the Master.
    connect_discogs()
    stub_discogs()
    MusicBrainz.Discographies.queue_cross_link(artist().id, "musicbrainz")
    drain()
    :ok = Cantella.Acquisition.Wanting.apply_mode(artist().id)

    titles =
      Cantella.Acquisition.Wanted
      |> Repo.all()
      |> Enum.map(&Cantella.Catalogue.key(&1.title))

    assert titles == Enum.uniq(titles)

    # Each merged entry shows as Wanted, whichever key it was Wanted under.
    wanted = Cantella.Acquisition.Wanting.for_artist(artist().id)
    list = Checklist.checklist(editor, artist().id)

    for entry <- entries(list),
        Enum.any?(
          before,
          &(Cantella.Catalogue.key(&1.title) == Cantella.Catalogue.key(entry.item.title))
        ) do
      assert Cantella.Acquisition.Wanting.entry_wanted(wanted, entry), entry.item.title
    end
  end
end
