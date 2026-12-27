defmodule Cantella.NamingTest do
  use Cantella.DataCase, async: true

  alias Cantella.{ExternalLink, Naming, Repo}
  alias Cantella.Catalogue.{Artist, Release, Track}
  alias Cantella.Library.{AudioFile, StorageRoot}
  alias Cantella.RipLogs.Log

  defp vars(release, track, file \\ nil) do
    file =
      file ||
        %AudioFile{
          id: Ecto.UUID.generate(),
          relative_path: "old/x.flac",
          bitrate: 1_000_000,
          duration_ms: 125_000
        }

    Naming.variables(release, track, file)
  end

  setup do
    shining = %Artist{id: Ecto.UUID.generate(), name: "Shining"}

    tracks =
      for {n, title} <- [{1, "The Madness and the Damage Done"}, {3, "Exit Sun"}] do
        %Track{
          title: title,
          track_number: n,
          disc_number: 1,
          artist: shining,
          artist_id: shining.id
        }
      end

    blackjazz = %Release{title: "Blackjazz", date: "2010", artist: shining, tracks: tracks}
    %{blackjazz: blackjazz, exit_sun: List.last(tracks)}
  end

  test "Picard's default gives artist/album/track title", %{blackjazz: r, exit_sun: t} do
    assert Naming.path(Naming.default_pattern(), vars(r, t), ".flac") ==
             {:ok, "Shining/Blackjazz/03 Exit Sun.flac"}
  end

  test "Picard's default prefixes the disc on multi-disc albums and the artist on compilations" do
    cross = %Artist{id: Ecto.UUID.generate(), name: "David Cross"}
    va = %Artist{id: Ecto.UUID.generate(), name: "Various Artists"}
    filter = %Artist{id: Ecto.UUID.generate(), name: "Filter & The Crystal Method"}

    lunch = %Track{
      title: "Lunch With Frankenstein",
      track_number: 1,
      disc_number: 1,
      artist: cross,
      artist_id: cross.id
    }

    disc2 = %Track{
      title: "Bonus",
      track_number: 1,
      disc_number: 2,
      artist: cross,
      artist_id: cross.id
    }

    shut_up = %Release{title: "Shut Up, You Fucking Baby!", artist: cross, tracks: [lunch, disc2]}

    assert Naming.path(Naming.default_pattern(), vars(shut_up, lunch), ".mp3") ==
             {:ok, "David Cross/Shut Up, You Fucking Baby!/01-01 Lunch With Frankenstein.mp3"}

    trip = %Track{
      title: "(Can't You) Trip Like I Do",
      track_number: 1,
      disc_number: 1,
      artist: filter,
      artist_id: filter.id
    }

    other = %Track{
      title: "Long Hard Road Out Of Hell",
      track_number: 2,
      disc_number: 1,
      artist: va,
      artist_id: va.id
    }

    spawn = %Release{
      title: "Spawn The Album",
      artist: va,
      compilation: true,
      tracks: [trip, other]
    }

    assert Naming.path(Naming.default_pattern(), vars(spawn, trip), ".m4a") ==
             {:ok,
              "Various Artists/Spawn The Album/01 Filter & The Crystal Method - (Can't You) Trip Like I Do.m4a"}
  end

  test "values can't make folders and names are safe everywhere", %{blackjazz: r, exit_sun: t} do
    acdc = %Artist{id: Ecto.UUID.generate(), name: "AC/DC"}
    r = %{r | artist: acdc, title: "What? \"Live\": 1/2..."}
    t = %{t | title: "...Hidden <test> | ok. "}

    assert Naming.path("%albumartist%/%album%/%title%", vars(r, t), ".flac") ==
             {:ok, "AC_DC/What_ _Live__ 1_2/___Hidden _test_ _ ok.flac"}
  end

  test "a pattern can't leave its Storage Root", %{blackjazz: r, exit_sun: t} do
    assert Naming.path("/../../etc/%title%", vars(r, t), ".flac") == {:ok, "etc/Exit Sun.flac"}
    assert {:error, _} = Naming.path("%missing%/ / .", vars(r, t), ".flac")
  end

  test "long names are shortened, keeping the extension", %{blackjazz: r, exit_sun: t} do
    {:ok, path} =
      Naming.path("%title%", vars(r, %{t | title: String.duplicate("é", 300)}), ".flac")

    assert byte_size(path) <= 255
    assert String.ends_with?(path, "é.flac")
  end

  test "file variables", %{blackjazz: r, exit_sun: t} do
    assert {:ok, "1000 2_05 flac x"} =
             Naming.path("%_bitrate% %_length% %_extension% %_filename%", vars(r, t), "")
  end

  test "edition variables from the Release", %{blackjazz: r, exit_sun: t} do
    r = %{
      r
      | label: "Indie Recordings",
        catalog_number: "INDIE045CD",
        barcode: "7090014380451",
        media: "CD",
        country: "NO"
    }

    assert {:ok, "Indie Recordings/INDIE045CD/NO/CD/Exit Sun.flac"} =
             Naming.path(
               "%label%/%catalognumber%/%releasecountry%/%media%/%title%",
               vars(r, t),
               ".flac"
             )
  end

  test "release type and status from file tags", %{blackjazz: r, exit_sun: t} do
    file = %AudioFile{
      id: Ecto.UUID.generate(),
      relative_path: "typed.flac",
      tags: %{"RELEASETYPE" => ["album", "live"], "RELEASESTATUS" => ["official"]}
    }

    assert {:ok, "album; live/official/Exit Sun.flac"} =
             Naming.path("%releasetype%/%releasestatus%/%title%", vars(r, t, file), ".flac")
  end

  # The library's pattern with a Verified folder for Releases with rip
  # logs, and a folder for each kind of release.
  @sectioned """
  %albumartist%/
  $if(%_verified%,Verified/,)
  $if($ne($replace($lower(%releasetype%),compilation,),$lower(%releasetype%)),Compilations/,
  $if($ne($replace($lower(%releasetype%),live,),$lower(%releasetype%)),Live/,
  $if($ne($replace($lower(%releasetype%),single,),$lower(%releasetype%)),Singles/,
  $if($ne($replace($lower(%releasetype%),ep,),$lower(%releasetype%)),EPs/,
  $if($ne($replace($lower(%releasetype%),album,),$lower(%releasetype%)),Albums/,)))))
  %album%$if(%catalognumber%, \\(%catalognumber%\\))/%title%
  """

  defp saved(release) do
    artist = Repo.insert!(%Artist{name: "Shining", name_key: "shining"})

    saved =
      Repo.insert!(%Release{title: "Blackjazz", grouping_key: "blackjazz", artist_id: artist.id})

    %{release | id: saved.id}
  end

  defp musicbrainz_type!(release, type) do
    Repo.insert!(%ExternalLink{
      subject_type: "release",
      subject_id: release.id,
      source: "musicbrainz",
      external_id: Ecto.UUID.generate(),
      status: :linked,
      origin: :tags,
      details: %{"facts" => %{"release_type" => type}}
    })
  end

  test "a Release with a rip log is %_verified%", %{blackjazz: r, exit_sun: t} do
    r = saved(r)

    assert Naming.path(@sectioned, vars(r, t), ".flac") ==
             {:ok, "Shining/Blackjazz/Exit Sun.flac"}

    Repo.insert!(%Log{release_id: r.id, path: "/music/x.log", ripper: "XLD", signature: :signed})

    assert Naming.path(@sectioned, vars(r, t), ".flac") ==
             {:ok, "Shining/Verified/Blackjazz/Exit Sun.flac"}
  end

  test "without a release type tag, the linked MusicBrainz release's", %{
    blackjazz: r,
    exit_sun: t
  } do
    r = saved(r)
    musicbrainz_type!(r, "ep")

    assert Naming.path(@sectioned, vars(r, t), ".flac") ==
             {:ok, "Shining/EPs/Blackjazz/Exit Sun.flac"}

    # The file's own tag stands.
    file = %AudioFile{
      id: Ecto.UUID.generate(),
      relative_path: "typed.flac",
      tags: %{"RELEASETYPE" => ["album", "live"]}
    }

    assert Naming.path(@sectioned, vars(r, t, file), ".flac") ==
             {:ok, "Shining/Live/Blackjazz/Exit Sun.flac"}
  end

  test "a Storage Root's own pattern, else the library's" do
    import Cantella.AccountsFixtures
    admin = scope_fixture(:admin)
    root = %StorageRoot{naming_pattern: nil}

    assert Naming.library_pattern() == Naming.default_pattern()
    :ok = Naming.put_library_pattern(admin, "%album%/%title%")
    assert Naming.pattern_for(root) == "%album%/%title%"
    assert Naming.pattern_for(%StorageRoot{naming_pattern: "%title%"}) == "%title%"
    assert {:error, "$foo isn't supported"} = Naming.put_library_pattern(admin, "$foo(x)")
    :ok = Naming.put_library_pattern(admin, "  ")
    assert Naming.library_pattern() == Naming.default_pattern()

    assert {:error, :unauthorized} =
             Naming.put_library_pattern(scope_fixture(:editor), "%title%")
  end

  test "a release whose discs have numbers of their own is named by all of them", %{
    blackjazz: r,
    exit_sun: t
  } do
    r = %{r | catalog_number: "PHCD-29", naming_facts: nil}
    assert vars(r, t)["catalognumber"] == "PHCD-29"

    facts = %{verified: false, release_type: nil, catalog_numbers: ["PHCD-29", "PHCD-29X"]}
    r = %{r | naming_facts: facts}
    # A "/" can't be in a folder name: the full-width one is used, as in "INFECT／LIB".
    assert vars(r, t)["catalognumber"] == "PHCD-29 ／ PHCD-29X"
  end
end
