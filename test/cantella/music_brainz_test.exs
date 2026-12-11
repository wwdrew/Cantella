defmodule Cantella.MusicBrainzTest do
  # The contact is app-wide config, so these run apart from async tests.
  use Cantella.DataCase, async: false

  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures
  import Cantella.MusicBrainzFixtures

  use Oban.Testing, repo: Cantella.Repo

  alias Cantella.{Editions, ExternalLink, Library, MusicBrainz}
  alias Cantella.Catalogue.{Artist, Release}

  @moduletag :tmp_dir

  defp scan!(dir, folders) do
    admin = scope_fixture(:admin)

    {:ok, root} =
      Library.create_storage_root(admin, %{
        name: "Music #{System.unique_integer([:positive])}",
        path: dir
      })

    shining = %{"artist" => "Shining", "album_artist" => "Shining"}

    for {folder, tags} <- folders, n <- [1, 2] do
      audio_file!(Path.join([dir, folder, "#{n}.flac"]),
        tags: Map.merge(shining, Map.merge(tags, %{"title" => "T#{n}", "track" => "#{n}"})),
        seconds: n / 10
      )
    end

    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)
    Oban.drain_queue(queue: :musicbrainz, with_safety: false, with_recursion: true)
  end

  defp release(title), do: Repo.get_by!(Release, title: title)

  defp link(type, id), do: MusicBrainz.linked(type, id)

  describe "switched on" do
    setup %{tmp_dir: dir} do
      connect_musicbrainz()
      stub_musicbrainz()

      scan!(dir, [
        {"blackjazz",
         %{
           "album" => "Blackjazz",
           "date" => "2010",
           "MUSICBRAINZ_ALBUMID" => blackjazz_cd(),
           "MUSICBRAINZ_ALBUMARTISTID" => shining()
         }},
        {"hwp",
         %{
           "album" => "Blackjazz Live at the Heavy Water Plant",
           "date" => "2024",
           "BARCODE" => "3617387955389"
         }},
        {"grindstone",
         %{"album" => "Grindstone", "date" => "2007", "CATALOGNUMBER" => "RCD2066"}},
        {"animal", %{"album" => "Animal", "date" => "2018"}},
        {"london", %{"album" => "2011-11-10 London", "date" => "2011"}}
      ])

      %{editor: scope_fixture(:editor)}
    end

    test "a Release whose tags carry a MusicBrainz release ID links from them, with its Artist" do
      cd = release("Blackjazz")

      assert %ExternalLink{origin: :tags, name: "Blackjazz", details: details} =
               link("release", cd.id)

      assert %{
               "label" => "Indie Recordings",
               "catalog_number" => "INDIE045CD",
               "barcode" => "7090014381281",
               "media" => "CD",
               "country" => "NO",
               "release_type" => "album",
               "release_status" => "official",
               "original_date" => "2010-01-18",
               "release_group_mbid" => "cd5183e5-d9b2-44f2-8a66-63a20c08614c",
               "album_artist_mbid" => _
             } = details["facts"]

      assert details["discogs_release_id"] == "2131338"

      # Its tags say which edition it is, so it isn't searched for.
      refute Editions.search_for(cd.id, "musicbrainz")

      artist = Repo.get_by!(Artist, name: "Shining")
      assert %ExternalLink{external_id: id, origin: :tags} = link("artist", artist.id)
      assert id == shining()
    end

    test "a Release found by its barcode alone links by itself, then learns its Discogs release" do
      hwp = release("Blackjazz Live at the Heavy Water Plant")

      assert %ExternalLink{origin: :matched, external_id: id, details: details} =
               link("release", hwp.id)

      assert id == hwp()
      assert details["facts"]["media"] == "Digital Media"
      assert details["facts"]["release_type"] == "album; live"
      assert details["facts"]["release_status"] == "official"
      assert details["discogs_release_id"] == "30001"
      assert %{outcome: :linked} = Editions.search_for(hwp.id, "musicbrainz")
    end

    test "two pressings sharing a catalogue number, or a title alone, wait for an Editor", %{
      editor: editor
    } do
      grindstone = release("Grindstone")
      search = Editions.search_for(grindstone.id, "musicbrainz")
      assert Editions.waiting?(search)

      assert [
               %{title: "Grindstone", year: 2007, disagrees: []},
               %{title: "Grindstone (2020 reissue)", disagrees: ["year"]}
             ] = search.candidates

      animal = release("Animal")
      assert [%{agrees: agrees}] = Editions.search_for(animal.id, "musicbrainz").candidates
      assert "catalog_number" not in agrees and "barcode" not in agrees

      # Nothing found still waits so an Editor can free-text or paste.
      london = release("2011-11-10 London")
      assert %{outcome: :none} = Editions.search_for(london.id, "musicbrainz")
      assert Editions.waiting?(Editions.search_for(london.id, "musicbrainz"))

      # Animal and Grindstone are each of one album, which is linked, so
      # nobody is asked which pressing; London's album is unknown.
      assert Enum.map(Editions.attention("musicbrainz"), & &1.title) == [
               "2011-11-10 London"
             ]

      [first | _] = search.candidates
      {:ok, _link} = Editions.choose(editor, first.id)
      Oban.drain_queue(queue: :musicbrainz, with_safety: false, with_recursion: true)
      assert %ExternalLink{origin: :confirmed} = link("release", grindstone.id)

      :ok = Editions.dismiss(editor, animal.id, "musicbrainz")
      :ok = Editions.dismiss(editor, london.id, "musicbrainz")
      assert Editions.attention("musicbrainz") == []

      # Turned down, so never linked by itself again.
      assert %ExternalLink{status: :rejected} =
               Repo.get_by(ExternalLink,
                 source: "musicbrainz",
                 subject_id: animal.id,
                 external_id: "bbbbbbbb-0000-4000-8000-000000002018"
               )
    end

    test "an Editor pastes a link, and unlinking means it's never linked again by itself", %{
      editor: editor
    } do
      london = release("2011-11-10 London")

      assert {:error, "That isn't a MusicBrainz release link."} =
               MusicBrainz.add_release_link(editor, london.id, "https://example.com/x")

      {:ok, link} =
        MusicBrainz.add_release_link(
          editor,
          london.id,
          "https://musicbrainz.org/release/#{blackjazz_cd()}"
        )

      Oban.drain_queue(queue: :musicbrainz, with_safety: false, with_recursion: true)
      assert %{name: "Blackjazz", origin: :added} = Repo.reload!(link)

      :ok = MusicBrainz.unlink(editor, link.id)
      refute link("release", london.id)
      assert {:error, :unauthorized} = MusicBrainz.unlink(scope_fixture(:viewer), link.id)
    end

    test "a MusicBrainz that isn't answering is noted, and the work waits" do
      stub_musicbrainz(fn conn -> Plug.Conn.send_resp(conn, 503, "slow down") end)

      :ok = Editions.search_again(scope_fixture(:editor), release("Animal").id, "musicbrainz")
      [job] = all_enqueued(queue: :musicbrainz)
      assert {:snooze, 60} = perform_job(MusicBrainz.Worker, job.args)
      assert %{failing_since: %DateTime{}} = MusicBrainz.status()
    end
  end

  test "switched off, nothing is asked of MusicBrainz", %{tmp_dir: dir} do
    stub_musicbrainz(fn _conn -> flunk("MusicBrainz was asked") end)
    scan!(dir, [{"animal", %{"album" => "Animal", "date" => "2018"}}])

    refute MusicBrainz.configured?()
    assert all_enqueued(queue: :musicbrainz) == []
    assert Repo.all(ExternalLink) == []
  end

  test "a Compilation release group sets the compilation fact" do
    facts =
      Cantella.MusicBrainz.Facts.facts(%{
        "id" => "aaaaaaaa-0000-4000-8000-00000000comp",
        "title" => "Sampler",
        "artist-credit" => [
          %{
            "name" => "Various Artists",
            "artist" => %{
              "id" => "89ad4ac3-39f7-470e-963a-56509c546377",
              "name" => "Various Artists"
            }
          }
        ],
        "release-group" => %{
          "id" => "bbbbbbbb-0000-4000-8000-00000000comp",
          "primary-type" => "Album",
          "secondary-types" => ["Compilation"]
        },
        "label-info" => [],
        "media" => []
      })

    assert facts["compilation"] == true
    assert facts["release_type"] == "album; compilation"
  end

  test "text-representation becomes language and script facts" do
    facts =
      Cantella.MusicBrainz.Facts.facts(%{
        "id" => "aaaaaaaa-0000-4000-8000-00000000lang",
        "title" => "Sampler",
        "artist-credit" => [],
        "release-group" => %{},
        "label-info" => [],
        "media" => [],
        "text-representation" => %{"language" => "nor", "script" => "Latn"}
      })

    assert facts["language"] == "nor"
    assert facts["script"] == "Latn"
  end

  test "recording work composers and ISRCs become track facts" do
    facts =
      Cantella.MusicBrainz.Facts.facts(%{
        "id" => "aaaaaaaa-0000-4000-8000-00000000comp",
        "title" => "Sampler",
        "artist-credit" => [],
        "release-group" => %{},
        "label-info" => [],
        "media" => [
          %{
            "position" => 1,
            "tracks" => [
              %{
                "id" => "tttttttt-0000-4000-8000-000000000001",
                "position" => 1,
                "title" => "One",
                "recording" => %{
                  "id" => "rrrrrrrr-0000-4000-8000-000000000001",
                  "isrcs" => ["usrc17607839"],
                  "relations" => [
                    %{
                      "type" => "performance",
                      "work" => %{
                        "relations" => [
                          %{
                            "type" => "composer",
                            "artist" => %{"name" => "Ada"}
                          },
                          %{
                            "type" => "composer",
                            "artist" => %{"name" => "Bea"}
                          }
                        ]
                      }
                    }
                  ]
                }
              }
            ]
          }
        ]
      })

    assert [%{"composer" => "Ada; Bea", "isrc" => "USRC17607839"}] = facts["tracks"]
  end
end
