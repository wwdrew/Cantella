defmodule Cantella.SuggestionsSourcesTest do
  # Tokens and contacts are app-wide config, so these run apart from async tests.
  use Cantella.DataCase, async: false

  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures
  import Cantella.DiscogsFixtures
  import Cantella.MusicBrainzFixtures

  alias Cantella.{ExternalLink, Library, Suggestions}
  alias Cantella.Catalogue.Release

  @moduletag :tmp_dir

  # MusicBrainz names the CD's label differently from Discogs.
  defp musicbrainz_label(label) do
    stub_musicbrainz(fn conn ->
      if conn.request_path == "/ws/2/release/#{blackjazz_cd()}" do
        Req.Test.json(conn, %{
          "id" => blackjazz_cd(),
          "title" => "Blackjazz",
          "country" => "NO",
          "barcode" => "7090014381281",
          "text-representation" => %{"language" => "eng", "script" => "Latn"},
          "artist-credit" => [
            %{
              "name" => "Shining",
              "artist" => %{
                "id" => shining(),
                "name" => "Shining",
                "sort-name" => "Shining"
              }
            }
          ],
          "release-group" => %{
            "id" => "cd5183e5-d9b2-44f2-8a66-63a20c08614c",
            "first-release-date" => "2010-01-18"
          },
          "label-info" => [%{"catalog-number" => "INDIE045CD", "label" => %{"name" => label}}],
          "media" => [
            %{
              "format" => "CD",
              "position" => 1,
              "tracks" => [
                %{
                  "id" => "aaaaaaaa-0000-4000-8000-000000000001",
                  "position" => 1,
                  "title" => "T1",
                  "recording" => %{"id" => madness()}
                },
                %{
                  "id" => "aaaaaaaa-0000-4000-8000-000000000002",
                  "position" => 2,
                  "title" => "T2",
                  "recording" => %{"id" => fisheye()}
                }
              ]
            }
          ]
        })
      else
        Cantella.MusicBrainzFixtures.answer(conn)
      end
    end)
  end

  setup %{tmp_dir: dir} do
    connect_discogs()
    stub_discogs()
    connect_musicbrainz()
    musicbrainz_label("Indie Recordings")
    admin = scope_fixture(:admin)

    {:ok, root} =
      Library.create_storage_root(admin, %{
        name: "Music #{System.unique_integer([:positive])}",
        path: dir
      })

    shining = %{"artist" => "Shining", "album_artist" => "Shining"}

    for {folder, tags} <- [
          {"blackjazz-cd",
           %{
             "album" => "Blackjazz",
             "date" => "2010",
             "DISCOGS" => "2131338",
             "MUSICBRAINZ_ALBUMID" => blackjazz_cd(),
             "RELEASECOUNTRY" => "SE"
           }},
          {"blackjazz-web",
           %{
             "album" => "Blackjazz",
             "date" => "2024",
             "DISCOGS_RELEASE_ID" => "30010",
             "MUSICBRAINZ_ALBUMID" => blackjazz_web()
           }}
        ],
        n <- [1, 2] do
      audio_file!(Path.join([dir, folder, "#{n}.flac"]),
        tags: Map.merge(shining, Map.merge(tags, %{"title" => "T#{n}", "track" => "#{n}"})),
        seconds: n / 10
      )
    end

    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)
    Oban.drain_queue(queue: :discogs, with_safety: false, with_recursion: true)
    Oban.drain_queue(queue: :musicbrainz, with_safety: false, with_recursion: true)

    %{
      editor: scope_fixture(:editor),
      cd: Repo.get_by!(Release, title: "Blackjazz", year: 2010),
      web: Repo.get_by!(Release, title: "Blackjazz", year: 2024)
    }
  end

  defp by_field(release), do: Map.new(Suggestions.for_release(release), &{&1.field, &1})

  test "sources that agree make one suggestion naming both; each adds its own IDs", %{cd: cd} do
    s = by_field(cd)

    assert %{kind: :gap, theirs: "Indie Recordings", sources: ["musicbrainz", "discogs"]} =
             s.label

    assert %{kind: :gap, sources: ["musicbrainz", "discogs"]} = s.barcode
    assert %{kind: :differs, ours: "SE", sources: ["musicbrainz", "discogs"]} = s.country

    # Agreed differs (not only empty gaps) are Fillable.
    {:ok, fillable} = Suggestions.fillable(scope_fixture(:editor))
    %{gaps: fill_gaps} = Enum.find(fillable, &(&1.release.id == cd.id))

    assert %{kind: :differs, theirs: "NO", ours: "SE"} =
             Enum.find(fill_gaps, &(&1.field == :country))

    # Discogs styles become Suggested genres (styles preferred over genres).
    assert %{kind: :gap, theirs: ["Jazz-Rock", "Avantgarde"], sources: ["discogs"]} = s.genre

    assert %{kind: :gap, theirs: "2010-01-18", sources: ["musicbrainz"]} = s.original_date

    assert %{kind: :gap, theirs: "eng", sources: ["musicbrainz"]} = s.language
    assert %{kind: :gap, theirs: "Latn", sources: ["musicbrainz"]} = s.script

    assert %{kind: :gap, theirs: "227594", sources: ["discogs"]} = s.discogs_master_id

    assert %{kind: :gap, theirs: "cd5183e5-d9b2-44f2-8a66-63a20c08614c", sources: ["musicbrainz"]} =
             s.release_group_mbid

    assert %{kind: :gap, sources: ["musicbrainz"]} = s.album_artist_mbid
    # Already in the files.
    refute Map.has_key?(s, :release_mbid)
    refute Map.has_key?(s, :discogs_release_id)

    assert %{kind: :gap, sources: ["musicbrainz"], tracks: tracks} = s.track_ids
    assert map_size(tracks) == 2

    assert Enum.all?(Map.values(tracks), fn edits ->
             Map.has_key?(edits, :recording_mbid) and Map.has_key?(edits, :release_track_mbid) and
               Map.has_key?(edits, :artist_mbid)
           end)
  end

  test "sources that disagree: the Main source decides, the other is listed as differing", %{
    cd: cd,
    editor: editor
  } do
    musicbrainz_label("Indie Recordings Norway")
    link = Cantella.MusicBrainz.linked("release", cd.id)
    :ok = Cantella.MusicBrainz.perform(%{"task" => "release_details", "link_id" => link.id})

    assert %{kind: :gap, theirs: "Indie Recordings Norway", sources: ["musicbrainz"]} =
             by_field(cd).label

    assert %{
             value: "Indie Recordings Norway",
             others: [%{value: "Indie Recordings", sources: ["discogs"]}]
           } =
             Enum.find(Suggestions.differences(cd), &(&1.field == :label))

    assert Suggestions.edits(cd, [:label, :barcode]) == %{
             label: "Indie Recordings Norway",
             barcode: "7090014381281"
           }

    # With Discogs as the Main source, it decides instead.
    :ok = Cantella.Suggestions.MainSource.set(scope_fixture(:admin), "discogs")
    assert %{theirs: "Indie Recordings", sources: ["discogs"]} = by_field(cd).label
    :ok = Cantella.Suggestions.MainSource.set(scope_fixture(:admin), "musicbrainz")

    :ok = Suggestions.keep(editor, cd.id, :label)
    refute Map.has_key?(by_field(cd), :label)

    # A source saying something new brings it back.
    musicbrainz_label("Indie")
    :ok = Cantella.MusicBrainz.perform(%{"task" => "release_details", "link_id" => link.id})
    assert %{kind: :gap, theirs: "Indie"} = by_field(cd).label
  end

  test "a pair both sources call one album is one suggestion naming both", %{cd: cd, web: web} do
    assert [%{releases: {a, b}, sources: ["discogs", "musicbrainz"], master: "227594"}] =
             Suggestions.grouping()

    assert Enum.sort([a.id, b.id]) == Enum.sort([cd.id, web.id])

    # With Discogs's link gone, MusicBrainz still suggests it.
    Repo.update_all(
      from(l in ExternalLink, where: l.source == "discogs" and l.subject_type == "release"),
      set: [status: :rejected]
    )

    assert [%{sources: ["musicbrainz"], master: nil, release_group: "cd5183e5" <> _}] =
             Suggestions.grouping()
  end

  test "compilation is Suggested when MusicBrainz marks the release group a Compilation", %{
    cd: cd
  } do
    stub_musicbrainz(fn conn ->
      if conn.request_path == "/ws/2/release/#{blackjazz_cd()}" do
        Req.Test.json(conn, %{
          "id" => blackjazz_cd(),
          "title" => "Blackjazz",
          "country" => "NO",
          "barcode" => "7090014381281",
          "artist-credit" => [
            %{
              "name" => "Shining",
              "artist" => %{"id" => shining(), "name" => "Shining", "sort-name" => "Shining"}
            }
          ],
          "release-group" => %{
            "id" => "cd5183e5-d9b2-44f2-8a66-63a20c08614c",
            "first-release-date" => "2010-01-18",
            "primary-type" => "Album",
            "secondary-types" => ["Compilation"]
          },
          "label-info" => [
            %{"catalog-number" => "INDIE045CD", "label" => %{"name" => "Indie Recordings"}}
          ],
          "media" => [
            %{
              "format" => "CD",
              "position" => 1,
              "tracks" => [
                %{
                  "id" => "aaaaaaaa-0000-4000-8000-000000000001",
                  "position" => 1,
                  "title" => "T1",
                  "recording" => %{"id" => madness()}
                },
                %{
                  "id" => "aaaaaaaa-0000-4000-8000-000000000002",
                  "position" => 2,
                  "title" => "T2",
                  "recording" => %{"id" => fisheye()}
                }
              ]
            }
          ]
        })
      else
        Cantella.MusicBrainzFixtures.answer(conn)
      end
    end)

    link = Cantella.MusicBrainz.linked("release", cd.id)
    :ok = Cantella.MusicBrainz.perform(%{"task" => "release_details", "link_id" => link.id})

    assert %{kind: :gap, theirs: true, sources: ["musicbrainz"]} = by_field(cd).compilation
  end
end
