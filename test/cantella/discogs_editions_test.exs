defmodule Cantella.Discogs.EditionsTest do
  # The token is app-wide config, so these run apart from async tests.
  use Cantella.DataCase, async: false

  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures
  import Cantella.DiscogsFixtures

  alias Cantella.{Discogs, Library}
  alias Cantella.Catalogue.Release
  alias Cantella.Editions

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    connect_discogs()
    admin = scope_fixture(:admin)

    {:ok, root} =
      Library.create_storage_root(admin, %{
        name: "Music #{System.unique_integer([:positive])}",
        path: dir
      })

    shining = %{"artist" => "Shining", "album_artist" => "Shining"}

    for {folder, tags} <- [
          {"hwp",
           Map.merge(shining, %{
             "album" => "Blackjazz Live at the Heavy Water Plant",
             "date" => "2024",
             "BARCODE" => "3617387955389"
           })},
          {"dirty-bomb",
           %{
             "artist" => "KMFDM",
             "album_artist" => "KMFDM",
             "album" => "Dirty Bomb (KGC)",
             "date" => "2006.12.14",
             "CatalogueNumber" => "KMFDM004",
             "Label" => "KMFDM Records",
             "Media" => "WEB",
             "Barcode" => "[None]"
           }},
          {"grindstone",
           Map.merge(shining, %{
             "album" => "Grindstone",
             "date" => "2007",
             "CATALOGNUMBER" => "RCD2066"
           })},
          {"animal", Map.merge(shining, %{"album" => "Animal", "date" => "2018"})},
          {"one-one-one",
           Map.merge(shining, %{
             "album" => "One One One",
             "date" => "2013",
             "MEDIA" => "Vinyl",
             "DISCOGS_MASTER_RELEASE_ID" => "500"
           })},
          {"london", Map.merge(shining, %{"album" => "2011-11-10 London", "date" => "2011"})}
        ],
        n <- [1, 2] do
      audio_file!(Path.join([dir, folder, "#{n}.flac"]),
        tags: Map.merge(tags, %{"title" => "T#{n}", "track" => "#{n}"}),
        seconds: n / 10
      )
    end

    me = self()

    stub_discogs(fn conn ->
      send(me, {:discogs, conn.request_path, conn.query_string})
      answer(conn)
    end)

    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)
    Oban.drain_queue(queue: :discogs, with_safety: false, with_recursion: true)

    %{editor: scope_fixture(:editor)}
  end

  defp release(title), do: Repo.get_by!(Release, title: title)

  test "a unique barcode or catalogue number match with nothing disagreeing links by itself" do
    hwp = Discogs.linked("release", release("Blackjazz Live at the Heavy Water Plant").id)
    assert %{external_id: "30001", origin: :matched, details: %{"master_id" => 504}} = hwp

    # By catalogue number and label, the WEB media agreeing with "File".
    assert %{external_id: "30002", origin: :matched} =
             Discogs.linked("release", release("Dirty Bomb (KGC)").id)

    # The credited Artist comes with it.
    assert %{external_id: "272635"} =
             Discogs.linked("artist", release("Animal").artist_id)
  end

  test "doubt waits for an Editor, with the evidence; nothing found waits too" do
    # Catalogue number agrees; track count and titled tracklist don't.
    grindstone = Editions.search_for(release("Grindstone").id, "discogs")
    assert Editions.waiting?(grindstone)

    assert [
             %{
               external_id: "30003",
               agrees: agrees,
               disagrees: disagrees,
               tracks: 10,
               tracklist: tracklist
             }
           ] = grindstone.candidates

    assert "catalog_number" in agrees
    assert "tracks" in disagrees
    assert "tracklist" in disagrees
    assert length(tracklist) == 10
    assert hd(tracklist)["title"] == "Grindstone 1"

    mapping = Editions.mapping_preview(release("Grindstone").id, hd(grindstone.candidates))
    assert mapping.kind == :tracklist
    assert mapping.matched == 0
    assert mapping.total == 2

    # Only the title.
    animal = Editions.search_for(release("Animal").id, "discogs")
    assert Editions.waiting?(animal)
    assert Enum.map(animal.candidates, & &1.external_id) == ["5011", "5021"]

    london = Editions.search_for(release("2011-11-10 London").id, "discogs")
    assert %{outcome: :none, candidates: []} = london
    assert Editions.waiting?(london)

    # The versions of the Master the tags give, the vinyl agreeing.
    assert [vinyl, cd] = Editions.search_for(release("One One One").id, "discogs").candidates
    assert %{external_id: "6002", disagrees: []} = vinyl
    assert "media" in vinyl.agrees
    assert %{external_id: "6001", disagrees: ["media"]} = cd

    assert Enum.map(Editions.attention("discogs"), & &1.title) == [
             "2011-11-10 London",
             "Animal",
             "Grindstone",
             "One One One"
           ]

    assert %{editions: %{count: 4}} = Discogs.attention(scope_fixture(:editor))
  end

  test "an Editor free-text searches when Discogs found nothing", %{editor: editor} do
    london = release("2011-11-10 London")
    assert %{outcome: :none} = Editions.search_for(london.id, "discogs")

    :ok = Editions.search_again(editor, london.id, "discogs", "Shining London")
    Oban.drain_queue(queue: :discogs, with_safety: false, with_recursion: true)

    search = Editions.search_for(london.id, "discogs")
    assert search.query == "Shining London"
    assert Editions.waiting?(search)
    assert [%{external_id: "30010"}] = search.candidates

    {:ok, _} = Editions.choose(editor, hd(search.candidates).id)
    Oban.drain_queue(queue: :discogs, with_safety: false)
    assert %{external_id: "30010", origin: :confirmed} = Discogs.linked("release", london.id)
  end

  test "an Editor chooses, turns down, or pastes a link", %{editor: editor} do
    [first | _] = Editions.search_for(release("Animal").id, "discogs").candidates
    {:ok, _link} = Editions.choose(editor, first.id)
    Oban.drain_queue(queue: :discogs, with_safety: false)

    assert %{external_id: "5011", origin: :confirmed} =
             Discogs.linked("release", release("Animal").id)

    :ok = Editions.dismiss(editor, release("Grindstone").id, "discogs")
    :ok = Editions.dismiss(editor, release("One One One").id, "discogs")
    :ok = Editions.dismiss(editor, release("2011-11-10 London").id, "discogs")
    assert Editions.attention("discogs") == []

    london = release("2011-11-10 London")
    assert {:error, _} = Discogs.add_release_link(editor, london.id, "not a link")

    {:ok, _} =
      Discogs.add_release_link(
        editor,
        london.id,
        "https://www.discogs.com/release/2131338-Shining-Blackjazz"
      )

    Oban.drain_queue(queue: :discogs, with_safety: false)

    assert %{origin: :added, name: "Blackjazz", details: %{"master_id" => 227_594}} =
             Discogs.linked("release", london.id)

    assert {:error, :unauthorized} =
             Editions.dismiss(scope_fixture(:viewer), london.id, "discogs")
  end

  test "an unlinked match is never linked again by itself", %{editor: editor} do
    hwp = release("Blackjazz Live at the Heavy Water Plant")
    :ok = Discogs.unlink(editor, Discogs.linked("release", hwp.id).id)

    :ok = Editions.search_again(editor, hwp.id, "discogs")
    Oban.drain_queue(queue: :discogs, with_safety: false)

    refute Discogs.linked("release", hwp.id)
    search = Editions.search_for(hwp.id, "discogs")
    assert Editions.waiting?(search)
    assert [%{external_id: "30001", rejection: :unlinked}] = search.candidates
  end

  test "searches by catalogue number with the label, or else the Artist", %{editor: editor} do
    dirty_bomb = release("Dirty Bomb (KGC)")
    :ok = Discogs.unlink(editor, Discogs.linked("release", dirty_bomb.id).id)
    flush()

    for release <- [dirty_bomb, release("Grindstone")] do
      :ok = Editions.search_again(editor, release.id, "discogs")
    end

    Oban.drain_queue(queue: :discogs, with_safety: false)

    assert %{"catno" => "KMFDM004", "label" => "KMFDM Records"} = searched("catno")
    assert %{"catno" => "RCD2066", "artist" => "Shining"} = searched("catno")
  end

  # The next search's params that include `key`.
  defp searched(key) do
    receive do
      {:discogs, "/database/search", query} ->
        params = URI.decode_query(query)
        if Map.has_key?(params, key), do: params, else: searched(key)

      {:discogs, _, _} ->
        searched(key)
    after
      0 -> flunk("no search by #{key}")
    end
  end

  test "comparing ignores spacing, and knows country codes" do
    ours = %{
      barcode: "3617387955389",
      catalog_number: "INDIE 045 CD",
      label: "Indie Recordings",
      country: "NO",
      media: "CD",
      year: 2010,
      tracks: 9,
      tracklist: []
    }

    theirs = %{
      barcodes: ["3 617387 955389"],
      catnos: ["INDIE045CD"],
      labels: ["Indie Recordings"],
      country: "Norway",
      formats: ["CD", "Album"],
      year: 2010,
      tracks: 9,
      tracklist: []
    }

    assert %{agrees: agrees, disagrees: []} = Editions.compare(theirs, ours)
    assert length(agrees) == 7

    assert %{disagrees: ["country", "media"]} =
             Editions.compare(%{theirs | country: "Germany", formats: ["Vinyl", "LP"]}, ours)
  end

  test "a match score from how much agrees, with strong evidence counting most" do
    score = &Editions.score(%{agrees: &1, disagrees: &2})

    assert score.([], []) == nil
    assert score.(["year"], []) < 50
    assert score.(["barcode", "catalog_number"], []) >= 80
    assert score.(["barcode", "catalog_number", "tracks", "label", "year"], []) > 85

    # A strong detail disagreeing weighs more than the same one agreeing helps.
    assert score.(["catalog_number", "tracks"], ["barcode"]) <
             score.(["catalog_number", "tracks"], [])

    assert score.(["year"], ["barcode", "catalog_number"]) < 20
    assert score.(["recordings"], []) > score.(["tracks"], [])

    assert Editions.match_level(95) == :likely
    assert Editions.match_level(60) == :possible
    assert Editions.match_level(30) == :unlikely
  end

  test "titled tracklists agree or disagree by disc, number and title" do
    ours = %{
      barcode: nil,
      catalog_number: nil,
      label: nil,
      country: nil,
      media: nil,
      year: nil,
      tracks: 2,
      tracklist: [
        %{disc: 1, number: 1, title: "The Madness And The Damage Done"},
        %{disc: 1, number: 2, title: "Fisheye"}
      ]
    }

    matching = %{
      barcodes: [],
      catnos: [],
      labels: [],
      country: nil,
      formats: [],
      year: nil,
      tracks: 2,
      tracklist: [
        %{"disc" => 1, "number" => 1, "title" => "The Madness and the Damage Done"},
        %{"disc" => 1, "number" => 2, "title" => "Fisheye"}
      ]
    }

    assert "tracklist" in Editions.compare(matching, ours).agrees

    assert "tracklist" in Editions.compare(
             %{
               matching
               | tracklist: [
                   %{"disc" => 1, "number" => 1, "title" => "Exit Sun"},
                   %{"disc" => 1, "number" => 2, "title" => "Fisheye"}
                 ]
             },
             ours
           ).disagrees

    # Untitled rows are not evidence either way.
    assert "tracklist" not in (Editions.compare(
                                 %{matching | tracklist: [%{"disc" => 1, "number" => 1}]},
                                 ours
                               ).agrees ++
                                 Editions.compare(
                                   %{matching | tracklist: [%{"disc" => 1, "number" => 1}]},
                                   ours
                                 ).disagrees)
  end

  test "lengths agree within five seconds and disagree beyond, without vetoing titles" do
    ours = %{
      barcode: nil,
      catalog_number: nil,
      label: nil,
      country: nil,
      media: nil,
      year: nil,
      tracks: 1,
      tracklist: [%{disc: 1, number: 1, title: "Fisheye", duration_ms: 180_000}]
    }

    close = %{
      barcodes: [],
      catnos: [],
      labels: [],
      country: nil,
      formats: [],
      year: nil,
      tracks: 1,
      tracklist: [
        %{"disc" => 1, "number" => 1, "title" => "Fisheye", "duration_ms" => 183_000}
      ]
    }

    assert %{agrees: agrees} = Editions.compare(close, ours)
    assert "tracklist" in agrees
    assert "lengths" in agrees

    far = %{
      close
      | tracklist: [
          %{"disc" => 1, "number" => 1, "title" => "Fisheye", "duration_ms" => 200_000}
        ]
    }

    assert %{agrees: agrees, disagrees: disagrees} = Editions.compare(far, ours)
    assert "tracklist" in agrees
    assert "lengths" in disagrees
  end

  defp flush do
    receive do
      {:discogs, _, _} -> flush()
    after
      0 -> :ok
    end
  end
end
