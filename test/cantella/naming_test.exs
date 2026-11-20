defmodule Cantella.NamingTest do
  use Cantella.DataCase, async: true

  alias Cantella.Naming
  alias Cantella.Catalogue.{Artist, Release, Track}
  alias Cantella.Library.{AudioFile, StorageRoot}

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
             {:ok, "David Cross/Shut Up, You Fucking Baby!/1-01 Lunch With Frankenstein.mp3"}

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
end
