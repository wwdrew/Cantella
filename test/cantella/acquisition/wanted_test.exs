defmodule Cantella.Acquisition.WantedTest do
  # Writes settings or Storage Roots other tests also write: run alone, or the
  # unique indexes deadlock.
  use Cantella.DataCase, async: false
  use Oban.Testing, repo: Cantella.Repo

  import Cantella.AcquisitionFixtures

  alias Cantella.Acquisition.{
    Download,
    QualityProfile,
    ReleaseProfile,
    Result,
    Rules,
    Wanted,
    Wanting
  }

  alias Cantella.{AccountsFixtures, Repo, Settings}

  describe "Download Rules" do
    defp result(title, attrs \\ []) do
      struct(%Result{title: title, quality: Cantella.Acquisition.Quality.parse(title)}, attrs)
    end

    test "quality, required and ignored words decide; then order, preferred words, seeders" do
      profiles = %{
        quality: %QualityProfile{
          name: "Lossless",
          qualities: ~w(flac_24 flac alac),
          cutoff: "flac"
        },
        release: %ReleaseProfile{
          name: "Mine",
          required: [],
          ignored: ["vinyl rip"],
          preferred: [%{"term" => "log", "score" => 10}, %{"term" => "cue", "score" => 5}]
        },
        metadata: nil
      }

      judged =
        Rules.judge(
          [
            result("Shining - Blackjazz [MP3 320]", seeders: 90),
            result("Shining - Blackjazz [FLAC]", seeders: 50),
            result("Shining - Blackjazz [FLAC] log cue", seeders: 3),
            result("Shining - Blackjazz [FLAC] Vinyl Rip", seeders: 99),
            result("Shining - Blackjazz 24bit FLAC", seeders: 1)
          ],
          profiles
        )

      assert Enum.map(judged, &{&1.result.title, &1.ok}) == [
               {"Shining - Blackjazz 24bit FLAC", true},
               {"Shining - Blackjazz [FLAC] log cue", true},
               {"Shining - Blackjazz [FLAC]", true},
               {"Shining - Blackjazz [FLAC] Vinyl Rip", false},
               {"Shining - Blackjazz [MP3 320]", false}
             ]

      assert Enum.at(judged, 3).reasons == ["has “vinyl rip”"]
      assert Enum.at(judged, 4).reasons == ["MP3 320 isn't in the Lossless profile"]
      assert Enum.at(judged, 1).score == 15

      # A required word must be there.
      required = put_in(profiles.release.required, ["log"])

      assert [%{ok: true}, %{ok: false, reasons: ["has none of “log”"]}] =
               Rules.judge([result("Blackjazz FLAC log"), result("Blackjazz FLAC")], required)
    end

    test "for one edition, a result naming its catalogue number ranks first among equals" do
      profiles = %{quality: nil, release: nil, metadata: nil}

      [first, _] =
        Rules.judge(
          [
            result("Shining - Blackjazz [FLAC]", seeders: 50),
            result("Shining - Blackjazz INDIE045CD [FLAC]", seeders: 1)
          ],
          profiles,
          "2010 · CD · Indie Recordings INDIE045CD · Norway"
        )

      assert first.result.title =~ "INDIE045CD"
    end

    test "the cutoff" do
      profile = %QualityProfile{qualities: ~w(flac_24 flac alac), cutoff: "flac"}
      assert Rules.cutoff_met?(profile, "flac_24")
      assert Rules.cutoff_met?(profile, "flac")
      refute Rules.cutoff_met?(profile, "alac")
      refute Rules.cutoff_met?(profile, "mp3_320")
    end

    test "the library's defaults, and an Artist's own" do
      assert %{
               quality: %{name: "Lossless"},
               release: %{name: "Logs and cues"},
               metadata: %{name: "Albums and EPs"}
             } =
               Rules.profiles(nil)

      scope = AccountsFixtures.scope_fixture(:admin)

      {:ok, mp3} =
        Rules.save(scope, Rules.new(:quality), %{
          "name" => "MP3",
          "qualities" => ["mp3_v0", "mp3_320"],
          "cutoff" => "mp3_320"
        })

      assert mp3.qualities == ["mp3_320", "mp3_v0"]

      artist =
        Repo.insert!(%Cantella.Catalogue.Artist{
          name: "Shining",
          name_key: "shining-#{System.unique_integer([:positive])}"
        })

      :ok = Wanting.set_artist(scope, artist.id, %{"quality_profile_id" => mp3.id})
      assert Rules.profiles(artist.id).quality.id == mp3.id
      assert Rules.profiles(nil).quality.name == "Lossless"

      assert {:error, %Ecto.Changeset{}} =
               Rules.save(scope, Rules.new(:quality), %{
                 "name" => "Bad",
                 "qualities" => ["flac"],
                 "cutoff" => "mp3_320"
               })
    end
  end

  describe "Wanted" do
    setup do
      stub_acquisition()
      admin = AccountsFixtures.scope_fixture(:admin)
      editor = AccountsFixtures.scope_fixture(:editor)
      connect_prowlarr(admin)
      qbittorrent_fixture()

      artist =
        Repo.insert!(%Cantella.Catalogue.Artist{
          name: "Shining",
          name_key: "shining-#{System.unique_integer([:positive])}"
        })

      %{editor: editor, artist: artist}
    end

    defp want(editor, artist) do
      {:ok, wanted} =
        Wanting.want(editor, %{
          artist_id: artist.id,
          source: "discogs",
          item_type: "master",
          item_id: "227594",
          title: "Blackjazz",
          year: 2010
        })

      wanted
    end

    test "wanting searches, and grabs the best result the rules allow, by itself", %{
      editor: editor,
      artist: artist
    } do
      wanted = want(editor, artist)

      assert_enqueued(
        worker: Cantella.Acquisition.Worker,
        args: %{"task" => "search_wanted", "wanted_id" => wanted.id}
      )

      :ok = Wanting.search(wanted)

      # The Lossless profile's best is the 24-bit FLAC, a magnet link.
      download = Repo.one!(Download)

      assert {download.title, download.automatic, download.wanted_id} ==
               {"Shining - Blackjazz 24bit FLAC", true, wanted.id}

      assert download.grabbed_by_id == editor.user.id
      assert Repo.reload!(wanted).last_result == "Grabbed “Shining - Blackjazz 24bit FLAC”"

      # Not grabbed again while it's downloading.
      :ok = Wanting.search(wanted)
      assert Repo.aggregate(Download, :count) == 1
      assert Repo.reload!(wanted).last_result == "Already being downloaded"

      # Fulfilled once imported.
      :ok = Wanting.fulfil(download)
      assert {:ok, []} = Wanting.missing(editor)
    end

    test "nothing that fits the rules, nothing grabbed", %{editor: editor, artist: artist} do
      admin = AccountsFixtures.scope_fixture(:admin)

      {:ok, strict} =
        Rules.save(admin, Rules.new(:release), %{"name" => "Strict", "required" => ["web"]})

      Settings.put("release_profile_id", strict.id)

      :ok = artist |> then(&want(editor, &1)) |> Wanting.search()
      assert Repo.aggregate(Download, :count) == 0

      assert [%Wanted{last_result: "Found 4, but none fits the Download Rules"}] =
               Repo.all(Wanted)
    end

    test "the feeds are read for anything Wanted", %{editor: editor, artist: artist} do
      wanted = want(editor, artist)
      :ok = Wanting.rss_sync()

      assert [%Download{title: "Shining - Blackjazz (2010) [FLAC] log", wanted_id: id}] =
               Repo.all(Download)

      assert id == wanted.id
      assert Repo.reload!(wanted).last_result =~ "from a feed"
    end
  end
end
