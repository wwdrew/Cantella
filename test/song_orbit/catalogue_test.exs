defmodule SongOrbit.CatalogueTest do
  use SongOrbit.DataCase, async: true

  import SongOrbit.AccountsFixtures

  alias SongOrbit.Catalogue
  alias SongOrbit.Catalogue.{Artist, FieldProvenance, Recording, Release, TagFields, Track}
  alias SongOrbit.Library.{AudioFile, FileType, StorageRoot}

  setup do
    %{
      root:
        Repo.insert!(%StorageRoot{
          name: "Music #{System.unique_integer([:positive])}",
          path: "/music/#{System.unique_integer([:positive])}"
        })
    }
  end

  defp file!(root, path, tags) do
    Repo.insert!(%AudioFile{
      storage_root_id: root.id,
      relative_path: path,
      format: :flac,
      size: 1,
      mtime: DateTime.utc_now(:second),
      last_seen_at: DateTime.utc_now(),
      inspected_at: DateTime.utc_now(:second),
      duration_ms: 200_000,
      tags: Map.new(tags, fn {k, v} -> {k, List.wrap(v)} end)
    })
  end

  defp catalogue!(root) do
    :ok = Catalogue.perform_cataloguing(root.id)
  end

  defp release!(title),
    do: Repo.get_by!(Release, title: title) |> Repo.preload([:artist, :tracks])

  test "groups an album's tracks, across discs, under its album artist", %{root: root} do
    for {disc, track, title} <- [{"1/2", "1", "Saturday Night Live"}, {"2/2", "1", "Pride"}] do
      file!(root, "Cross/#{disc}-#{track}.mp3", %{
        "TPE1" => "David Cross",
        "TALB" => "Shut Up, You Fucking Baby!",
        "TDRC" => "2002",
        "TPOS" => disc,
        "TRCK" => "#{track}/9",
        "TIT2" => title
      })
    end

    catalogue!(root)

    release = release!("Shut Up, You Fucking Baby!")
    assert release.artist.name == "David Cross"
    assert release.year == 2002
    refute release.compilation

    assert release.tracks |> Enum.map(&{&1.disc_number, &1.track_number}) |> Enum.sort() == [
             {1, 1},
             {2, 1}
           ]
  end

  test "a compilation without an album artist is by Various Artists", %{root: root} do
    for {artist, n} <- [
          {"Korn & The Dust Brothers", "4/14"},
          {"Slayer & Atari Teenage Riot", "13/14"}
        ] do
      file!(root, "Spawn/#{n}.m4a", %{
        "©ART" => artist,
        "©alb" => "Spawn The Album",
        "©day" => "1997",
        "cpil" => "1",
        "trkn" => n,
        "©nam" => "Track #{n}"
      })
    end

    catalogue!(root)

    release = release!("Spawn The Album")
    assert release.compilation
    assert release.artist.name == "Various Artists"
    assert length(release.tracks) == 2
    assert Repo.get_by!(Artist, name: "Korn & The Dust Brothers")
  end

  test "an album with no album artist is by its track artist", %{root: root} do
    file!(root, "Shining/01.flac", %{
      "ARTIST" => "Shining",
      "ALBUM" => "Blackjazz",
      "DATE" => "2010",
      "TRACKNUMBER" => "1",
      "TITLE" => "The Madness and the Damage Done"
    })

    file!(root, "Shining Live/01.flac", %{
      "ARTIST" => "Shining",
      "ALBUMARTIST" => "Shining",
      "ALBUM" => "Blackjazz Live at the Heavy Water Plant",
      "DATE" => "2024-06-13",
      "TRACKNUMBER" => "1",
      "TITLE" => "The Madness and the Damage Done"
    })

    catalogue!(root)

    assert release!("Blackjazz").artist.name == "Shining"
    assert Repo.aggregate(Artist, :count) == 1

    # Same artist and title, but no audio evidence: two Recordings (ADR-0003).
    assert Repo.aggregate(Recording, :count) == 2
  end

  describe "albums without an album artist" do
    defp album!(root, dir, album, tracks) do
      for {artist, n} <- tracks do
        file!(root, "#{dir}/#{n}.flac", %{
          "ARTIST" => artist,
          "ALBUM" => album,
          "DATE" => "2010",
          "TRACKNUMBER" => n,
          "TITLE" => "Track #{n}"
        })
      end
    end

    test "a guest on one track doesn't split the album", %{root: root} do
      album!(root, "Shining/Blackjazz", "Blackjazz", [
        {"Shining", "1"},
        {"Shining feat. Ihsahn", "2"},
        {"Shining", "3"}
      ])

      catalogue!(root)

      assert [release] = Repo.all(Release) |> Repo.preload([:artist, tracks: :artist])
      assert release.artist.name == "Shining"
      refute release.compilation

      assert release.tracks |> Enum.map(& &1.artist.name) |> Enum.sort() ==
               ["Shining", "Shining", "Shining feat. Ihsahn"]
    end

    test "with no artist on half its tracks, it's by Various Artists", %{root: root} do
      album!(root, "OST", "Natural Born Killers", [
        {"Leonard Cohen", "1"},
        {"L7", "2"},
        {"Nine Inch Nails", "3"}
      ])

      catalogue!(root)

      assert [release] = Repo.all(Release) |> Repo.preload(:artist)
      assert release.artist.name == "Various Artists"
      assert release.compilation
    end

    test "disc folders count as one album folder", %{root: root} do
      album!(root, "Blackjazz Live/CD1", "Blackjazz Live", [{"Shining", "1"}])
      album!(root, "Blackjazz Live/CD2", "Blackjazz Live", [{"Shining feat. Ihsahn", "2"}])

      catalogue!(root)

      assert [%Release{} = release] = Repo.all(Release) |> Repo.preload(:artist)
      assert release.artist.name == "Shining"
    end

    test "a tie goes to the artist who comes first", %{root: root} do
      album!(root, "Split", "Split 7\"", [{"Shining", "1"}, {"Enslaved", "2"}])
      catalogue!(root)

      assert [%Release{artist: %Artist{name: "Shining"}}] =
               Repo.all(Release) |> Repo.preload(:artist)
    end

    test "same title in different folders by different artists stays apart", %{root: root} do
      album!(root, "Pantera/Hits", "Greatest Hits", [{"Pantera", "1"}])
      album!(root, "Queen/Hits", "Greatest Hits", [{"Queen", "1"}])
      catalogue!(root)
      assert Repo.aggregate(Release, :count) == 2
    end
  end

  test "Tracks share a Recording only when they carry the same MusicBrainz ID", %{root: root} do
    mbid = "b1a9c0e9-d987-4042-ae91-78d6a3267d69"

    for album <- ["Low", "The Singles Collection"] do
      file!(root, "#{album}/01.flac", %{
        "ARTIST" => "David Bowie",
        "ALBUM" => album,
        "TRACKNUMBER" => "1",
        "TITLE" => "Sound and Vision",
        "MUSICBRAINZ_TRACKID" => mbid
      })
    end

    catalogue!(root)

    assert [%Recording{musicbrainz_id: ^mbid}] = Repo.all(Recording)
    assert Repo.aggregate(Track, :count) == 2
  end

  test "two files of the same Track are a Duplicate, not two Tracks", %{root: root} do
    tags = %{
      "ARTIST" => "Pantera",
      "ALBUM" => "Cowboys from Hell",
      "TRACKNUMBER" => "01",
      "TITLE" => "Cowboys from Hell"
    }

    a = file!(root, "flac/01.flac", tags)
    b = file!(root, "mp3/01.mp3", tags)

    catalogue!(root)

    assert [track] = Repo.all(Track)
    assert Repo.reload!(a).track_id == track.id and Repo.reload!(b).track_id == track.id
  end

  test "re-cataloguing after a tag change moves the file without duplicates", %{root: root} do
    file =
      file!(root, "kgc.flac", %{
        "ARTIST" => "KGC",
        "ALBUM" => "Dirty Bomb (KGC) (WEB)",
        "DATE" => "2006.12.14",
        "TRACKNUMBER" => "01",
        "TITLE" => "Intro"
      })

    catalogue!(root)
    assert release!("Dirty Bomb (KGC) (WEB)").date == "2006-12-14"
    recording_id = Repo.reload!(file).recording_id

    catalogue!(root)
    assert Repo.aggregate(Track, :count) == 1

    file
    |> Repo.reload!()
    |> Ecto.Changeset.change(
      catalogued_at: nil,
      tags: %{
        "ARTIST" => ["KGC"],
        "ALBUM" => ["Dirty Bomb"],
        "DATE" => ["2006"],
        "TRACKNUMBER" => ["1"],
        "TITLE" => ["Intro"]
      }
    )
    |> Repo.update!()

    catalogue!(root)

    assert [%Release{title: "Dirty Bomb"}] = Repo.all(Release)
    assert Repo.aggregate(Track, :count) == 1
    assert Repo.aggregate(Artist, :count) == 1
    assert Repo.reload!(file).recording_id == recording_id
  end

  test "files without an album get a Recording but no Track", %{root: root} do
    file = file!(root, "loose.flac", %{"ARTIST" => "L7", "TITLE" => "Shitlist"})
    catalogue!(root)
    catalogue!(root)

    file = Repo.reload!(file)
    refute file.track_id
    assert %Recording{title: "Shitlist"} = Repo.get!(Recording, file.recording_id)
    assert Repo.aggregate(Recording, :count) == 1
  end

  test "records every value as imported from its file, keeping the previous value", %{root: root} do
    file =
      file!(root, "a.flac", %{
        "ARTIST" => "Pantera",
        "ALBUM" => "Vulgar Display",
        "TITLE" => "Walk"
      })

    catalogue!(root)
    track = Repo.one!(Track)

    assert %FieldProvenance{source: "imported", value: "Walk", audio_file_id: id} =
             Repo.get_by!(FieldProvenance,
               subject_type: "track",
               subject_id: track.id,
               field: "title"
             )

    assert id == file.id

    file
    |> Repo.reload!()
    |> Ecto.Changeset.change(
      catalogued_at: nil,
      tags: %{"ARTIST" => ["Pantera"], "ALBUM" => ["Vulgar Display"], "TITLE" => ["walk"]}
    )
    |> Repo.update!()

    catalogue!(root)

    # Same position (no track number: matched by title, case-insensitively).
    assert %FieldProvenance{value: "walk", previous_value: "Walk"} =
             Repo.get_by!(FieldProvenance,
               subject_type: "track",
               subject_id: track.id,
               field: "title"
             )
  end

  test "removes what no file uses any more", %{root: root} do
    file =
      file!(root, "a.flac", %{
        "ARTIST" => "Pantera",
        "ALBUM" => "Vulgar Display",
        "TITLE" => "Walk"
      })

    catalogue!(root)
    Repo.delete!(file)
    catalogue!(root)

    for schema <- [Track, Release, Recording, Artist, FieldProvenance] do
      assert Repo.aggregate(schema, :count) == 0
    end
  end

  test "a Release's file types: one per format and FLAC resolution, best first", %{root: root} do
    tags = fn n ->
      %{"ARTIST" => "Shining", "ALBUM" => "Blackjazz", "TRACKNUMBER" => n, "TITLE" => "T#{n}"}
    end

    for {path, format, depth, rate, missing} <- [
          {"cd/01.flac", :flac, 16, 44_100, nil},
          {"hires/01.flac", :flac, 24, 96_000, nil},
          {"hires/02.flac", :flac, 24, 96_000, nil},
          {"mp3/01.mp3", :mp3, nil, 44_100, nil},
          {"gone/01.m4a", :m4a, 16, 44_100, DateTime.utc_now(:second)}
        ] do
      file = file!(root, path, tags.(Path.basename(path, Path.extname(path))))

      file
      |> Ecto.Changeset.change(
        format: format,
        bit_depth: depth,
        sample_rate: rate,
        missing_since: missing
      )
      |> Repo.update!()
    end

    catalogue!(root)
    viewer = scope_fixture(:viewer)

    {:ok, %{entries: [release]}} = Catalogue.list_releases(viewer)

    # The missing M4A doesn't count.
    assert release.file_types == [
             %FileType{format: :flac, lossless: true, resolution: {24, 96_000}},
             %FileType{format: :flac, lossless: true, resolution: {16, 44_100}},
             %FileType{format: :mp3, lossless: false, resolution: nil}
           ]

    assert {:ok, %{file_types: [_, _, _]}} = Catalogue.get_release(viewer, release.id)
  end

  test "counts the catalogue", %{root: root} do
    file!(root, "a.flac", %{"ARTIST" => "Pantera", "ALBUM" => "Vulgar Display", "TITLE" => "Walk"})

    catalogue!(root)
    assert {:ok, %{tracks: 1, releases: 1, artists: 1}} = Catalogue.stats(scope_fixture(:viewer))
  end

  describe "tag fields" do
    test "read the same field from each tag format" do
      assert %{track_number: 3, track_total: 12, disc_number: 1} =
               TagFields.extract(%{"TRCK" => ["3/12"]})

      assert %{track_number: 2, track_total: 14} = TagFields.extract(%{"trkn" => ["2/14"]})

      assert %{track_number: 1, track_total: 9} =
               TagFields.extract(%{"TRACKNUMBER" => ["01"], "TRACKTOTAL" => ["09"]})

      assert %{compilation: false} = TagFields.extract(%{"cpil" => ["0"]})
      assert %{date: "2006-12-14", year: 2006} = TagFields.extract(%{"DATE" => ["2006.12.14"]})
      assert %{title: nil} = TagFields.extract(%{"TITLE" => ["  "]})
      assert %{album_artist: "Bowie"} = TagFields.extract(%{"album artist" => ["Bowie"]})
      assert %{recording_mbid: nil} = TagFields.extract(%{"MUSICBRAINZ_TRACKID" => ["not-an-id"]})
    end
  end
end
