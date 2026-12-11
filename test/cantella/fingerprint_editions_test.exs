defmodule Cantella.FingerprintEditionsTest do
  # Keys and contacts are app-wide config, so these run apart from async tests.
  use Cantella.DataCase, async: false

  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures
  import Cantella.AcoustIDFixtures
  import Cantella.MusicBrainzFixtures

  alias Cantella.{Editions, ExternalLink, Library, MusicBrainz}
  alias Cantella.Catalogue.Release
  alias Cantella.Library.AudioFile

  @moduletag :tmp_dir

  @cd "11111111-0000-4000-8000-000000002010"
  @vinyl "11111111-0000-4000-8000-000000002011"
  @best_of "11111111-0000-4000-8000-000000002099"
  @animal_cd "22222222-0000-4000-8000-000000002018"
  @animal_web "22222222-0000-4000-8000-000000002019"

  # MusicBrainz releases, as a lookup gives them.
  @releases %{
    @cd => %{
      "title" => "Blackjazz",
      "date" => "2010-01-18",
      "country" => "NO",
      "media" => [%{"format" => "CD", "track-count" => 2}]
    },
    @vinyl => %{
      "title" => "Blackjazz",
      "date" => "2010",
      "country" => "NO",
      "media" => [%{"format" => "12\" Vinyl", "track-count" => 2}]
    },
    @animal_cd => %{
      "title" => "Animal",
      "date" => "2018",
      "media" => [
        %{
          "format" => "CD",
          "track-count" => 2,
          "tracks" => [
            %{"position" => 1, "title" => "Animal"},
            %{"position" => 2, "title" => "Hole"}
          ]
        }
      ]
    },
    @animal_web => %{
      "title" => "Animal",
      "date" => "2018",
      "media" => [
        %{
          "format" => "Digital Media",
          "track-count" => 2,
          "tracks" => [
            %{"position" => 1, "title" => "Animal"},
            %{"position" => 2, "title" => "Hole"}
          ]
        }
      ]
    }
  }

  defp lookups(conn) do
    case conn.request_path do
      "/ws/2/release/" <> id when is_map_key(@releases, id) ->
        send(self(), {:looked_up, id})

        Req.Test.json(
          conn,
          Map.merge(@releases[id], %{
            "id" => id,
            "artist-credit" => [
              %{"name" => "Shining", "artist" => %{"id" => shining(), "name" => "Shining"}}
            ],
            "release-group" => %{"id" => "cd5183e5-d9b2-44f2-8a66-63a20c08614c"},
            "label-info" => []
          })
        )

      _ ->
        Cantella.MusicBrainzFixtures.answer(conn)
    end
  end

  defp on(releases),
    do: Enum.map(releases, fn {id, count} -> %{"id" => id, "track_count" => count} end)

  defp result(recording, releases),
    do: [
      %{
        "id" => uuid(recording),
        "score" => 0.96,
        "recordings" => [%{"id" => uuid(recording), "releases" => on(releases)}]
      }
    ]

  setup %{tmp_dir: dir} do
    connect_musicbrainz()
    connect_acoustid()
    stub_musicbrainz(&lookups/1)
    admin = scope_fixture(:admin)

    {:ok, root} =
      Library.create_storage_root(admin, %{
        name: "Music #{System.unique_integer([:positive])}",
        path: dir
      })

    for {folder, tags, seconds} <- [
          {"blackjazz",
           %{"album" => "Blackjazz", "date" => "2010", "MEDIA" => "CD", "RELEASECOUNTRY" => "NO"},
           [0.1, 0.2]},
          {"animal", %{"album" => "Animal", "date" => "2018"}, [0.3, 0.4]},
          {"london", %{"album" => "2011-11-10 London", "date" => "2011"}, [0.5, 0.6]}
        ],
        {s, n} <- Enum.with_index(seconds, 1) do
      audio_file!(Path.join([dir, folder, "#{n}.flac"]),
        tags:
          Map.merge(tags, %{
            "artist" => "Shining",
            "album_artist" => "Shining",
            "title" => "T#{n}",
            "track" => "#{n}"
          }),
        seconds: s
      )
    end

    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)

    hash = fn rel -> Repo.get_by!(AudioFile, relative_path: rel).audio_hash |> Base.encode16() end

    stub_acoustid(%{
      # Both tracks are on the CD and the vinyl; the first is on a best-of too.
      hash.("blackjazz/1.flac") => result("madness", [{@cd, 2}, {@vinyl, 2}, {@best_of, 18}]),
      hash.("blackjazz/2.flac") => result("fisheye", [{@cd, 2}, {@vinyl, 2}]),
      hash.("animal/1.flac") => result("animal", [{@animal_cd, 2}, {@animal_web, 2}]),
      hash.("animal/2.flac") => result("hole", [{@animal_cd, 2}, {@animal_web, 2}])
    })

    # MusicBrainz may search before AcoustID answers; it looks again once it does.
    Oban.drain_queue(queue: :musicbrainz, with_safety: false, with_recursion: true)
    Oban.drain_queue(queue: :acoustid, with_safety: false, with_recursion: true)
    Oban.drain_queue(queue: :catalogue)
    Oban.drain_queue(queue: :musicbrainz, with_safety: false, with_recursion: true)
    :ok
  end

  defp release(title), do: Repo.get_by!(Release, title: title)

  test "the fingerprints pick the album and the Edition details the edition" do
    assert %ExternalLink{external_id: @cd, origin: :matched} =
             MusicBrainz.linked("release", release("Blackjazz").id)
  end

  test "editions the details can't tell apart wait for an Editor, marked as the same recordings" do
    animal = release("Animal")
    search = Editions.search_for(animal.id, "musicbrainz")
    assert Editions.waiting?(search)
    assert Enum.map(search.candidates, & &1.external_id) == [@animal_cd, @animal_web]
    assert Enum.all?(search.candidates, &("recordings" in &1.agrees))

    mapping = Editions.mapping_preview(animal.id, hd(search.candidates))
    assert mapping.matched == 2
    assert mapping.total == 2
    assert Enum.all?(mapping.rows, & &1.by_sound)
  end

  test "editions that can't be told apart but are one album link the album" do
    animal = release("Animal")

    assert is_nil(MusicBrainz.linked("release", animal.id))

    assert %ExternalLink{external_id: "cd5183e5-d9b2-44f2-8a66-63a20c08614c", status: :linked} =
             MusicBrainz.Albums.linked(animal.id)

    # It takes the track numbers and names from the editions it was found by.
    assert %{details: %{"facts" => %{"tracks" => [%{"number" => 1}, %{"number" => 2}]}}} =
             MusicBrainz.Albums.linked(animal.id)

    # Album-level only: nothing that belongs to one edition.
    fields = animal |> Cantella.Suggestions.for_release() |> Enum.map(& &1.field)
    assert :release_group_mbid in fields

    refute Enum.any?(
             fields,
             &(&1 in [:label, :catalog_number, :barcode, :country, :media, :date])
           )
  end

  test "an album link stands aside once an edition is linked" do
    animal = release("Animal")
    assert MusicBrainz.Albums.linked(animal.id)

    Repo.insert!(%ExternalLink{
      subject_type: "release",
      subject_id: animal.id,
      source: "musicbrainz",
      external_id: @animal_cd,
      name: "Animal",
      status: :linked,
      origin: :confirmed,
      details: %{"facts" => %{"album" => "Animal", "label" => "Indie"}}
    })

    fields = animal |> Cantella.Suggestions.for_release() |> Enum.map(& &1.field)
    assert :label in fields
  end

  test "audio AcoustID doesn't know falls back to searching" do
    assert %{outcome: :none, candidates: []} =
             Editions.search_for(release("2011-11-10 London").id, "musicbrainz")
  end
end
