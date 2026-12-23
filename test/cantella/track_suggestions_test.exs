defmodule Cantella.TrackSuggestionsTest do
  # Tokens and contacts are app-wide config, so these run apart from async tests.
  use Cantella.DataCase, async: false

  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures
  import Cantella.DiscogsFixtures
  import Cantella.MusicBrainzFixtures

  alias Cantella.{Catalogue, Library, Suggestions, Tagging}
  alias Cantella.Catalogue.{Release, Track}
  alias Cantella.Media.Mutagen

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    connect_discogs()
    stub_discogs()
    connect_musicbrainz()
    stub_musicbrainz()
    admin = scope_fixture(:admin)

    {:ok, root} =
      Library.create_storage_root(admin, %{
        name: "Music #{System.unique_integer([:positive])}",
        path: dir
      })

    album = %{
      "album_artist" => "Shining",
      "album" => "Blackjazz",
      "date" => "2010",
      "DISCOGS" => "2131338",
      "MUSICBRAINZ_ALBUMID" => blackjazz_cd()
    }

    for {n, tags} <- [
          {1, %{"title" => "Madness", "artist" => "Shining", "track" => "1"}},
          # No track artist.
          {2, %{"title" => "Fisheye", "track" => "2"}},
          # No track number.
          {3, %{"title" => "Exit Sun", "artist" => "Shining"}}
        ] do
      audio_file!(Path.join([dir, "cd", "#{n}.flac"]),
        tags: Map.merge(album, tags),
        seconds: n / 10
      )
    end

    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)
    Oban.drain_queue(queue: :discogs, with_safety: false, with_recursion: true)
    Oban.drain_queue(queue: :musicbrainz, with_safety: false, with_recursion: true)

    %{root: root, editor: scope_fixture(:editor), cd: Repo.get_by!(Release, title: "Blackjazz")}
  end

  defp changes(cd) do
    for %{track: track, changes: changes} <- Suggestions.tracks_for_release(cd),
        change <- changes,
        into: %{},
        do: {{track.title, change.field}, change}
  end

  test "the full date fills the year's gap", %{cd: cd} do
    assert %{kind: :gap, ours: "2010", theirs: "2010-01-18", sources: ["musicbrainz", "discogs"]} =
             Enum.find(Suggestions.for_release(cd), &(&1.field == :date))

    # Release-group first release date fills original_date when the files lack it.
    assert %{kind: :gap, theirs: "2010-01-18", sources: ["musicbrainz"]} =
             Enum.find(Suggestions.for_release(cd), &(&1.field == :original_date))
  end

  test "under the year style a source's full date has nothing to add to a year", %{cd: cd} do
    :ok = Cantella.Settings.put("date_style", "year")
    refute Enum.find(Suggestions.for_release(cd), &(&1.field == :date))
  end

  test "each Track's title, artist and number, matched by place", %{cd: cd} do
    changes = changes(cd)

    # The sources spell it differently from each other: the Main source,
    # MusicBrainz, decides (ADR-0015).
    assert %{
             kind: :differs,
             ours: "Madness",
             theirs: "The Madness and the Damage Done",
             sources: ["musicbrainz"]
           } = changes[{"Madness", :title}]

    assert %{kind: :gap, theirs: "Shining", sources: ["musicbrainz", "discogs"]} =
             changes[{"Fisheye", :artist}]

    # Numbered by order, since the files' count and the sources' agree.
    assert %{kind: :gap, theirs: 3} = changes[{"Exit Sun", :track}]

    # MusicBrainz medium title → discsubtitle.
    assert %{kind: :gap, theirs: "Blackjazz", sources: ["musicbrainz"]} =
             changes[{"Fisheye", :discsubtitle}]

    # Composer: Discogs Composed By / Written-By agree with MusicBrainz.
    assert %{kind: :gap, theirs: "Jørgen Munkeby", sources: ["musicbrainz", "discogs"]} =
             changes[{"Madness", :composer}]

    assert %{kind: :gap, theirs: "Jørgen Munkeby", sources: ["musicbrainz", "discogs"]} =
             changes[{"Fisheye", :composer}]

    assert %{kind: :gap, theirs: "NO2EU1001010", sources: ["musicbrainz"]} =
             changes[{"Madness", :isrc}]

    refute Map.has_key?(changes, {"Fisheye", :title})
  end

  test "in Title Case the sources' spellings agree, and exceptions are kept", %{cd: cd} do
    admin = scope_fixture(:admin)
    :ok = Cantella.Casing.set_style(admin, :title)

    # "…And The…" and "…and the…" are one title now.
    assert %{
             kind: :differs,
             theirs: "The Madness And The Damage Done",
             sources: ["musicbrainz", "discogs"]
           } = changes(cd)[{"Madness", :title}]

    :ok = Cantella.Casing.set_exceptions(admin, "damage done")

    assert %{theirs: "The Madness And The damage done"} = changes(cd)[{"Madness", :title}]

    # Artist names and the like are never changed.
    assert %{theirs: "Shining"} = changes(cd)[{"Fisheye", :artist}]
  end

  test "accepted Track details are written through the preview", %{
    cd: cd,
    editor: editor,
    root: root
  } do
    madness = Repo.get_by!(Track, title: "Madness")
    fisheye = Repo.get_by!(Track, title: "Fisheye")
    exit_sun = Repo.get_by!(Track, title: "Exit Sun")

    wanted =
      Suggestions.parse_wanted(
        "track:#{madness.id}:title:musicbrainz,track:#{fisheye.id}:artist,track:#{exit_sun.id}:track"
      )

    {:ok, full} = Catalogue.get_release(editor, cd.id)
    tracks = Suggestions.track_edits(full, wanted)

    assert tracks == %{
             madness.id => %{title: "The Madness and the Damage Done"},
             fisheye.id => %{artist: "Shining"},
             exit_sun.id => %{track: 3}
           }

    {:ok, plan} = Tagging.plan(editor, full, %{release: %{}, tracks: tracks})
    {:ok, _} = Tagging.create_change(editor, full, plan)
    Oban.drain_queue(queue: :tags)

    tags = fn n ->
      {:ok, %{tags: tags}} = Mutagen.read(Path.join(root.path, "cd/#{n}.flac"))
      Map.new(tags, fn {k, v} -> {String.downcase(k), v} end)
    end

    assert tags.(1)["title"] == ["The Madness and the Damage Done"]
    assert tags.(2)["artist"] == ["Shining"]
    assert tags.(3)["tracknumber"] == ["3"]
  end

  test "Keep mine keeps a Track's own value", %{cd: cd, editor: editor} do
    madness = Repo.get_by!(Track, title: "Madness")
    :ok = Suggestions.keep(editor, cd.id, "track:#{madness.id}:title")
    refute Map.has_key?(changes(cd), {"Madness", :title})
  end

  test "Fill empty fields includes agreed Track gaps", %{cd: cd, editor: editor, root: root} do
    {:ok, fillable} = Suggestions.fillable(editor)
    %{gaps: gaps} = Enum.find(fillable, &(&1.release.id == cd.id))

    assert %{kind: :gap, theirs: "Jørgen Munkeby", track_edits: edits} =
             Enum.find(gaps, &(&1.field == :composer))

    assert map_size(edits) >= 2

    assert %{kind: :gap, theirs: "NO2EU1001010", track_edits: _} =
             Enum.find(gaps, &(&1.field == :isrc))

    {:ok, 1} = Suggestions.fill(editor, %{cd.id => [:composer, :isrc]})
    Oban.drain_queue(queue: :tags)

    {:ok, %{tags: tags}} = Mutagen.read(Path.join(root.path, "cd/1.flac"))
    tags = Map.new(tags, fn {k, v} -> {String.downcase(k), v} end)
    assert tags["composer"] == ["Jørgen Munkeby"]
    assert tags["isrc"] == ["NO2EU1001010"]
  end
end
