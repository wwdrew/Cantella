defmodule Cantella.Tagging.MoveTest do
  use Cantella.DataCase, async: true

  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures

  alias Cantella.{Catalogue, Library}
  alias Cantella.Catalogue.{Release, Track}
  alias Cantella.Library.{AudioFile, FileType}
  alias Cantella.Media.Mutagen
  alias Cantella.Tagging.{Move, Revert}

  @moduletag :tmp_dir

  @album_id "8d5b8e44-1d5c-4a5e-9c3b-2f0c1c9a7d11"
  @group_id "5f2c3a10-6b7e-4f0a-8e1d-9a4b2c7d6e55"

  setup %{tmp_dir: dir} do
    admin = scope_fixture(:admin)

    {:ok, root} =
      Library.create_storage_root(admin, %{
        name: "Music #{System.unique_integer([:positive])}",
        path: dir
      })

    track = fn rel, tags, seconds ->
      tags = Map.merge(%{artist: "Pantera", album_artist: "Pantera", date: "1990"}, tags)
      audio_file!(Path.join(dir, rel), tags: tags, seconds: seconds)
    end

    ids = %{"MUSICBRAINZ_ALBUMID" => @album_id, "MUSICBRAINZ_RELEASEGROUPID" => @group_id}

    # The FLACs carry MusicBrainz IDs, so they're grouped by them; the MP3s
    # of the same album don't, so they're a Release of their own.
    track.(
      "FLAC/01.flac",
      Map.merge(ids, %{album: "Cowboys from Hell", title: "Cowboys from Hell", track: "1"}),
      0.1
    )

    track.(
      "FLAC/02.flac",
      Map.merge(ids, %{album: "Cowboys from Hell", title: "Primal Concrete Sledge", track: "2"}),
      0.2
    )

    track.(
      "MP3/01.mp3",
      %{album: "Cowboys from Hell", title: "Cowboys from Hell", track: "1"},
      0.3
    )

    track.(
      "MP3/02.mp3",
      %{album: "Cowboys from Hell", title: "Primal Concrete Sledge", track: "2"},
      0.4
    )

    track.("Demos/01.flac", %{album: "Demos", title: "Something Else", track: "1"}, 0.5)

    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)

    %{root: root, editor: scope_fixture(:editor)}
  end

  defp release!(scope, rel) do
    %AudioFile{track_id: track_id} = Repo.get_by!(AudioFile, relative_path: rel)
    %Track{release_id: id} = Repo.get!(Track, track_id)
    {:ok, release} = Catalogue.get_release(scope, id)
    release
  end

  defp tags(root, rel) do
    {:ok, %{tags: tags}} = Mutagen.read(Path.join(root.path, rel))
    Map.new(tags, fn {k, v} -> {String.downcase(k), v} end)
  end

  defp move!(scope, source, params) do
    {:ok, plan} = Move.plan(scope, source, params)
    {:ok, change} = Move.create(scope, source, plan)
    Oban.drain_queue(queue: :tags)
    {plan, change}
  end

  defp all_tracks(release), do: Enum.map(release.tracks, & &1.id)

  test "merging writes the destination's album and IDs, and its tracks become Copies", %{
    editor: editor,
    root: root
  } do
    flac = release!(editor, "FLAC/01.flac")
    mp3 = release!(editor, "MP3/01.mp3")
    refute flac.id == mp3.id

    {plan, change} =
      move!(editor, mp3, %{track_ids: all_tracks(mp3), destination: {:release, flac.id}})

    assert change.kind == :move
    assert change.summary == "Merged Cowboys from Hell into Cowboys from Hell"
    assert plan.blocked == nil
    assert plan.warnings == []
    assert "2 tracks match ones already there, so they become Copies" in plan.notices

    # Written to the MP3s as ID3v2.4 TXXX frames, the names Picard uses.
    assert %{
             "txxx:musicbrainz album id" => [@album_id],
             "txxx:musicbrainz release group id" => [@group_id],
             "tit2" => ["Primal Concrete Sledge"]
           } = tags(root, "MP3/02.mp3")

    # One Release, the FLACs' own, with both files on each Track.
    refute Repo.get(Release, mp3.id)
    merged = release!(editor, "MP3/01.mp3")
    assert merged.id == flac.id
    assert Enum.map(merged.tracks, &length(&1.audio_files)) == [2, 2]
  end

  test "splitting tracks off makes a new Release and removes their MusicBrainz IDs", %{
    editor: editor,
    root: root
  } do
    flac = release!(editor, "FLAC/01.flac")
    [_, sledge] = flac.tracks

    {plan, _change} =
      move!(editor, flac, %{
        track_ids: [sledge.id],
        destination:
          {:new, %{album: "Cowboys from Hell (Demo)", album_artist: "Pantera", date: "1990"}}
      })

    assert "Removes the MusicBrainz album ID from 1 file" in plan.notices

    tags = tags(root, "FLAC/02.flac")
    assert tags["album"] == ["Cowboys from Hell (Demo)"]
    refute Map.has_key?(tags, "musicbrainz_albumid")
    refute Map.has_key?(tags, "musicbrainz_releasegroupid")

    # The source keeps its id and its other track; the moved one left it.
    kept = release!(editor, "FLAC/01.flac")
    assert kept.id == flac.id
    assert length(kept.tracks) == 1
    assert %Release{title: "Cowboys from Hell (Demo)"} = release!(editor, "FLAC/02.flac")
  end

  test "only the chosen file type moves", %{editor: editor, root: root} do
    mp3 = release!(editor, "MP3/01.mp3")
    demos = release!(editor, "Demos/01.flac")
    type = FileType.of(Repo.get_by!(AudioFile, relative_path: "MP3/01.mp3"))
    [first, _] = mp3.tracks

    {plan, _} =
      move!(editor, mp3, %{
        track_ids: [first.id],
        file_type: type,
        destination: {:release, demos.id},
        disc: 2
      })

    assert Enum.map(plan.files, & &1.file.relative_path) == ["MP3/01.mp3"]
    assert plan.summary == "Moved 1 track (MP3) from Cowboys from Hell to Demos"
    assert %{"talb" => ["Demos"], "tpos" => ["2"]} = tags(root, "MP3/01.mp3")
    assert release!(editor, "MP3/01.mp3").id == demos.id
  end

  test "warns when moved tracks would share a position with different tracks", %{
    editor: editor
  } do
    flac = release!(editor, "FLAC/01.flac")
    demos = release!(editor, "Demos/01.flac")
    [first, _] = flac.tracks
    params = %{track_ids: [first.id], destination: {:release, demos.id}}

    {:ok, plan} = Move.plan(editor, flac, params)

    assert ["1 track would share a position with different tracks. Set a disc number?"] =
             plan.warnings

    {:ok, plan} = Move.plan(editor, flac, Map.put(params, :disc, 2))
    assert plan.warnings == []
    assert {{1, nil}, {2, nil}} = plan.files |> hd() |> Map.fetch!(:fields) |> Map.fetch!(:disc)
  end

  test "each disc can go on a disc of its own choosing", %{editor: editor} do
    flac = release!(editor, "FLAC/01.flac")
    demos = release!(editor, "Demos/01.flac")
    params = %{track_ids: all_tracks(flac), destination: {:release, demos.id}}

    {:ok, plan} = Move.plan(editor, flac, Map.put(params, :disc, %{1 => 12}))
    assert plan.warnings == []
    assert Enum.all?(plan.files, &match?({{1, nil}, {12, nil}}, &1.fields.disc))

    # A disc left out keeps its number, so these two still clash.
    {:ok, plan} = Move.plan(editor, flac, Map.put(params, :disc, %{2 => 12}))
    assert [_] = plan.warnings
  end

  test "a new Release that would land back in its source can't be written", %{editor: editor} do
    mp3 = release!(editor, "MP3/01.mp3")
    new = %{album: "Cowboys From Hell", album_artist: "Pantera", date: "1990"}

    {:ok, plan} =
      Move.plan(editor, mp3, %{track_ids: all_tracks(mp3), destination: {:new, new}})

    assert plan.blocked =~ "These would stay in Cowboys from Hell"
    assert_raise FunctionClauseError, fn -> Move.create(editor, mp3, plan) end
  end

  test "a new Release matching another one joins it", %{editor: editor} do
    flac = release!(editor, "FLAC/01.flac")
    mp3 = release!(editor, "MP3/01.mp3")
    new = %{album: "Cowboys from Hell", album_artist: "Pantera", date: "1990"}

    {:ok, plan} =
      Move.plan(editor, flac, %{track_ids: all_tracks(flac), destination: {:new, new}})

    assert plan.blocked == nil
    assert plan.joins.id == mp3.id
  end

  test "undoing a merge brings the Release back", %{editor: editor, root: root} do
    flac = release!(editor, "FLAC/01.flac")
    mp3 = release!(editor, "MP3/01.mp3")

    {_plan, change} =
      move!(editor, mp3, %{track_ids: all_tracks(mp3), destination: {:release, flac.id}})

    assert Move.landed(change) == flac.id

    {:ok, undo} = Revert.plan(editor, {:change, change.id}, {:undo, change.id})
    {:ok, _} = Revert.create(editor, {:change, change.id}, undo)
    Oban.drain_queue(queue: :tags)

    refute Map.has_key?(tags(root, "MP3/01.mp3"), "txxx:musicbrainz album id")

    back = release!(editor, "MP3/01.mp3")
    refute back.id == flac.id
    assert back.title == "Cowboys from Hell"
    assert length(back.tracks) == 2
    assert length(release!(editor, "FLAC/01.flac").tracks) == 2
    assert release!(editor, "FLAC/01.flac").id == flac.id
  end

  test "suggests the same artist's Releases, and searches every one", %{editor: editor} do
    flac = release!(editor, "FLAC/01.flac")

    {:ok, suggested} =
      Catalogue.choose_releases(editor, "", artist_id: flac.artist_id, except: flac.id)

    assert suggested |> Enum.map(& &1.title) |> Enum.sort() == ["Cowboys from Hell", "Demos"]
    assert Enum.all?(suggested, &(&1.track_count > 0))

    {:ok, found} = Catalogue.choose_releases(editor, "demo", except: flac.id)
    assert Enum.map(found, & &1.title) == ["Demos"]
  end

  test "only Editors may move tracks", %{editor: editor} do
    mp3 = release!(editor, "MP3/01.mp3")

    assert {:error, :unauthorized} =
             Move.plan(scope_fixture(:viewer), mp3, %{
               track_ids: all_tracks(mp3),
               destination: {:release, mp3.id}
             })
  end
end
