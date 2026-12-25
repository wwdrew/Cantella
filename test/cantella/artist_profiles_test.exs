defmodule Cantella.ArtistProfilesTest do
  # Contacts and settings are app-wide, so these run apart from async tests.
  use Cantella.DataCase, async: false
  use Oban.Testing, repo: Cantella.Repo

  import Cantella.AudioFixtures
  import Cantella.MusicBrainzFixtures

  alias Cantella.{ArtistProfiles, ExternalLink}
  alias Cantella.Catalogue.{Artist, Release}

  @moduletag :tmp_dir

  @mbid "11111111-0000-4000-8000-000000000001"

  setup %{tmp_dir: dir} do
    connect_musicbrainz()
    jpg = File.read!(image!(Path.join(dir, "photo.jpg"), "testsrc", 800))

    Req.Test.stub(Cantella.MusicBrainz.Client, fn conn ->
      Req.Test.json(conn, %{
        "id" => @mbid,
        "name" => "Pop Will Eat Itself",
        "type" => "Group",
        "area" => %{"name" => "United Kingdom"},
        "life-span" => %{"begin" => "1986", "end" => nil, "ended" => false},
        "disambiguation" => "",
        "aliases" => [%{"name" => "PWEI"}, %{"name" => "Pop Will Eat Itself"}],
        "genres" => [%{"name" => "grebo", "count" => 3}, %{"name" => "industrial", "count" => 9}],
        "relations" => [
          %{"type" => "wikidata", "url" => %{"resource" => "https://www.wikidata.org/wiki/Q42"}}
        ]
      })
    end)

    Req.Test.stub(Cantella.Artwork.Client, fn conn ->
      case {conn.host, conn.request_path} do
        {"www.wikidata.org", "/wiki/Special:EntityData/Q42.json"} ->
          Req.Test.json(conn, %{
            "entities" => %{
              "Q42" => %{
                "claims" => %{
                  "P18" => [%{"mainsnak" => %{"datavalue" => %{"value" => "PWEI live.jpg"}}}]
                },
                "sitelinks" => %{"enwiki" => %{"title" => "Pop Will Eat Itself"}}
              }
            }
          })

        {"en.wikipedia.org", "/api/rest_v1/page/summary/Pop_Will_Eat_Itself"} ->
          Req.Test.json(conn, %{
            "type" => "standard",
            "extract" => "An English alternative rock band formed in 1986.",
            "content_urls" => %{"desktop" => %{"page" => "https://en.wikipedia.org/wiki/PWEI"}}
          })

        {"commons.wikimedia.org", "/w/api.php"} ->
          Req.Test.json(conn, %{
            "query" => %{
              "pages" => %{
                "1" => %{
                  "imageinfo" => [
                    %{
                      "thumburl" => "https://upload.wikimedia.org/thumb/pwei.jpg",
                      "descriptionurl" => "https://commons.wikimedia.org/wiki/File:PWEI_live.jpg",
                      "extmetadata" => %{
                        "Artist" => %{"value" => "<a href=\"x\">Jane Photographer</a>"},
                        "LicenseShortName" => %{"value" => "CC BY-SA 2.0"}
                      }
                    }
                  ]
                }
              }
            }
          })

        {"upload.wikimedia.org", _} ->
          Plug.Conn.send_resp(conn, 200, jpg)

        {"cdn.example.com", _} ->
          Plug.Conn.send_resp(conn, 200, jpg)
      end
    end)

    Req.Test.stub(Cantella.Deezer.Client, &Req.Test.json(&1, %{"data" => []}))

    %{jpg: jpg}
  end

  defp artist(name \\ "Pop Will Eat Itself", linked? \\ true) do
    artist = Repo.insert!(%Artist{name: name, sort_name: name, name_key: String.downcase(name)})

    Repo.insert!(%Release{
      artist_id: artist.id,
      title: "Cure for Sanity",
      year: 1990,
      grouping_key: "cure-#{name}"
    })

    if linked? do
      Repo.insert!(%ExternalLink{
        subject_type: "artist",
        subject_id: artist.id,
        source: "musicbrainz",
        external_id: @mbid,
        name: name,
        status: :linked,
        origin: :tags
      })
    end

    artist
  end

  test "a linked artist gets a Commons photo with its credit, a summary and facts" do
    artist = artist()

    assert {:ok, profile} = ArtistProfiles.refresh(artist.id)

    assert profile.photo_source == "Wikimedia Commons"
    assert profile.photo_credit == "Jane Photographer"
    assert profile.photo_license == "CC BY-SA 2.0"
    assert profile.photo_hash =~ ~r/\A[0-9a-f]{64}\z/
    assert profile.summary == "An English alternative rock band formed in 1986."
    assert profile.summary_url == "https://en.wikipedia.org/wiki/PWEI"
    assert profile.wikidata_id == "Q42"

    assert %{"type" => "Group", "country" => "United Kingdom", "begin" => "1986"} = profile.facts
    # Most-used genre first.
    assert profile.facts["genres"] == ["industrial", "grebo"]

    # Called here what MusicBrainz calls them: only the other names are kept.
    assert profile.facts["aliases"] == ["PWEI"]
    refute Map.has_key?(profile.facts, "now")

    assert ArtistProfiles.photos([artist.id]) == %{artist.id => profile.photo_hash}
  end

  test "Deezer's picture stands in only through the page MusicBrainz lists" do
    artist = artist()

    Req.Test.stub(Cantella.MusicBrainz.Client, fn conn ->
      Req.Test.json(conn, %{
        "id" => @mbid,
        "name" => "Foe",
        "relations" => [
          %{"type" => "streaming", "url" => %{"resource" => "https://www.deezer.com/artist/777"}}
        ]
      })
    end)

    Req.Test.stub(Cantella.Deezer.Client, fn conn ->
      assert conn.request_path == "/artist/777"
      Req.Test.json(conn, %{"picture_xl" => "https://cdn.example.com/yes.jpg"})
    end)

    assert {:ok, profile} = ArtistProfiles.refresh(artist.id)
    assert profile.photo_source == "Deezer"
    assert profile.photo_hash
    assert profile.summary == nil
  end

  test "an artist tagged with an old name keeps it, and shows the name now used" do
    artist = artist("Foe")

    Req.Test.stub(Cantella.MusicBrainz.Client, fn conn ->
      Req.Test.json(conn, %{
        "id" => @mbid,
        "name" => "Hannah Lou Clark",
        "aliases" => [%{"name" => "Foe"}, %{"name" => "Hannah Clark"}],
        "relations" => []
      })
    end)

    assert {:ok, profile} = ArtistProfiles.refresh(artist.id)
    assert profile.facts["now"] == "Hannah Lou Clark"
    assert profile.facts["aliases"] == ["Foe", "Hannah Clark"]
    assert Repo.get!(Cantella.Catalogue.Artist, artist.id).name == "Foe"
  end

  test "an artist MusicBrainz doesn't link gets no photo, never a name-match guess" do
    artist = artist("Foe", false)

    Req.Test.stub(Cantella.Deezer.Client, fn conn ->
      Req.Test.json(conn, %{
        "data" => [%{"name" => "Foe", "picture_xl" => "https://cdn.example.com/no.jpg"}]
      })
    end)

    assert {:ok, %{photo_hash: nil, photo_source: nil}} = ArtistProfiles.refresh(artist.id)
  end

  test "a source that isn't answering keeps nothing, so it's tried again" do
    artist = artist()
    Req.Test.stub(Cantella.MusicBrainz.Client, &Plug.Conn.send_resp(&1, 503, ""))

    assert {:error, :unavailable} = ArtistProfiles.refresh(artist.id)
    assert ArtistProfiles.get(artist.id) == nil
  end

  test "queue_due queues artists with no profile, once, and none while it's off" do
    artist = artist()

    assert ArtistProfiles.queue_due() == 1
    assert_enqueued(worker: ArtistProfiles.Worker, args: %{"artist_id" => artist.id})

    {:ok, _} = ArtistProfiles.refresh(artist.id)
    assert ArtistProfiles.queue_due() == 0

    # A new MusicBrainz link is looked up again.
    Repo.update_all(ExternalLink, set: [external_id: "22222222-0000-4000-8000-000000000002"])
    assert ArtistProfiles.queue_due() == 1

    Cantella.Settings.put("artist_profiles_enabled", false)
    assert ArtistProfiles.queue_due() == 0
  end

  test "the worker looks an artist up, and does nothing while it's off" do
    artist = artist()
    assert :ok = perform_job(ArtistProfiles.Worker, %{"artist_id" => artist.id})
    assert ArtistProfiles.get(artist.id)

    other = artist("Other", false)
    Cantella.Settings.put("artist_profiles_enabled", false)
    assert :ok = perform_job(ArtistProfiles.Worker, %{"artist_id" => other.id})
    assert ArtistProfiles.get(other.id) == nil
  end

  describe "choosing the photo" do
    import Cantella.AccountsFixtures

    test "removing a wrong photo keeps it off through the next look-up" do
      artist = artist()
      {:ok, found} = ArtistProfiles.refresh(artist.id)
      assert found.photo_hash

      assert :ok = ArtistProfiles.remove_photo(scope_fixture(:editor), artist.id)
      assert %{photo_hash: nil, photo_by_hand: true} = ArtistProfiles.get(artist.id)

      {:ok, again} = ArtistProfiles.refresh(artist.id)
      assert again.photo_hash == nil
      assert again.photo_by_hand
      # The rest is still brought up to date.
      assert again.summary
    end

    test "a pasted address becomes the photo, credited to nobody, and a later look-up keeps it",
         %{jpg: _} do
      artist = artist()
      scope = scope_fixture(:editor)

      assert :ok =
               ArtistProfiles.set_photo_from_url(
                 scope,
                 artist.id,
                 "https://cdn.example.com/p.jpg"
               )

      profile = ArtistProfiles.get(artist.id)
      assert profile.photo_source == "Added by you"
      assert profile.photo_page_url == "https://cdn.example.com/p.jpg"
      hash = profile.photo_hash

      {:ok, again} = ArtistProfiles.refresh(artist.id)
      assert again.photo_hash == hash
      assert again.photo_source == "Added by you"
    end

    test "a profile is made for an artist with none, and filled in later" do
      artist = artist()
      assert :ok = ArtistProfiles.remove_photo(scope_fixture(:editor), artist.id)
      assert ArtistProfiles.queue_due() == 1
    end

    test "text that isn't a picture, or a bad address, is refused", %{jpg: _} do
      artist = artist()
      scope = scope_fixture(:editor)

      assert {:error, :unreadable} = ArtistProfiles.set_photo(scope, artist.id, "not an image")

      assert {:error, :unreadable} =
               ArtistProfiles.set_photo_from_url(scope, artist.id, "nonsense")

      assert ArtistProfiles.get(artist.id) == nil
    end

    test "candidates come from Deezer and Commons, and choosing one keeps its credit" do
      artist = artist()
      scope = scope_fixture(:editor)

      Req.Test.stub(Cantella.Deezer.Client, fn conn ->
        assert conn.request_path == "/search/artist"

        Req.Test.json(conn, %{
          "data" => [
            %{
              "name" => "PWEI",
              "picture_xl" => "https://cdn.example.com/pwei.jpg",
              "picture_medium" => "https://cdn.example.com/pwei-m.jpg",
              "link" => "https://www.deezer.com/artist/1"
            }
          ]
        })
      end)

      assert {:ok, [deezer | _] = candidates} = ArtistProfiles.candidates(scope, artist.id)
      assert deezer.source == "Deezer"
      assert deezer.label == "PWEI"

      assert :ok = ArtistProfiles.choose_candidate(scope, artist.id, deezer)
      assert %{photo_source: "Deezer", photo_by_hand: true} = ArtistProfiles.get(artist.id)
      assert is_list(candidates)
    end

    test "a Commons candidate keeps its credit and licence" do
      artist = artist()
      scope = scope_fixture(:editor)

      assert :ok =
               ArtistProfiles.choose_candidate(scope, artist.id, %{
                 source: "Wikimedia Commons",
                 file: "PWEI live.jpg"
               })

      assert %{photo_credit: "Jane Photographer", photo_license: "CC BY-SA 2.0"} =
               ArtistProfiles.get(artist.id)
    end

    test "going back to the found photo drops the chosen one and looks again" do
      artist = artist()
      scope = scope_fixture(:editor)
      :ok = ArtistProfiles.remove_photo(scope, artist.id)

      assert :ok = ArtistProfiles.use_found_photo(scope, artist.id)
      assert %{photo_by_hand: false} = ArtistProfiles.get(artist.id)
      assert_enqueued(worker: ArtistProfiles.Worker, args: %{"artist_id" => artist.id})
    end

    test "a viewer can change nothing" do
      artist = artist()
      scope = scope_fixture(:viewer)

      assert {:error, :unauthorized} = ArtistProfiles.remove_photo(scope, artist.id)
      assert {:error, :unauthorized} = ArtistProfiles.set_photo(scope, artist.id, "x")

      assert {:error, :unauthorized} =
               ArtistProfiles.set_photo_from_url(scope, artist.id, "https://a.b/c.jpg")

      assert {:error, :unauthorized} = ArtistProfiles.candidates(scope, artist.id)
      assert {:error, :unauthorized} = ArtistProfiles.use_found_photo(scope, artist.id)
    end
  end
end
