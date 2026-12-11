defmodule Cantella.AcoustIDTest do
  # The key is app-wide config, so these run apart from async tests.
  use Cantella.DataCase, async: false

  import Ecto.Query, only: [from: 2]
  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures
  import Cantella.AcoustIDFixtures
  import Cantella.MusicBrainzFixtures

  use Oban.Testing, repo: Cantella.Repo

  alias Cantella.{AcoustID, Catalogue, Library, Suggestions, Tagging}
  alias Cantella.AcoustID.Fingerprint
  alias Cantella.Catalogue.{Recording, Release, Track}
  alias Cantella.Library.AudioFile
  alias Cantella.Media.Mutagen

  @moduletag :tmp_dir

  @fisheye "4f6d1f6a-0000-4000-8000-000000000001"
  @madness "4f6d1f6a-0000-4000-8000-000000000002"
  @madness_live "4f6d1f6a-0000-4000-8000-000000000003"

  # Silence of the same length is the same audio, so the CD's and the web
  # download's tracks share their audio; the live album's are its own.
  defp scan!(dir) do
    admin = scope_fixture(:admin)

    {:ok, root} =
      Library.create_storage_root(admin, %{
        name: "Music #{System.unique_integer([:positive])}",
        path: dir
      })

    shining = %{"artist" => "Shining", "album_artist" => "Shining"}

    for {folder, album, date, tracks} <- [
          {"cd", "Blackjazz", "2010",
           [{"The Madness and the Damage Done", 0.1}, {"Fisheye", 0.2}]},
          {"web", "Blackjazz", "2024",
           [{"The Madness and the Damage Done", 0.1}, {"Fisheye", 0.2}]},
          {"hwp", "Blackjazz Live at the Heavy Water Plant", "2024",
           [{"The Madness and the Damage Done", 0.3}, {"Exit Sun", 0.4}]},
          {"london", "2011-11-10 London", "2011", [{"Intro", 0.5}]}
        ],
        {{title, seconds}, n} <- Enum.with_index(tracks, 1) do
      audio_file!(Path.join([dir, folder, "#{n}.flac"]),
        tags:
          Map.merge(shining, %{
            "album" => album,
            "date" => date,
            "title" => title,
            "track" => "#{n}"
          }),
        seconds: seconds
      )
    end

    {:ok, _} = Library.start_scan(admin, root)
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)
    root
  end

  defp hash(root, rel),
    do:
      Repo.one!(
        from f in AudioFile,
          where: f.storage_root_id == ^root.id and f.relative_path == ^rel,
          select: f.audio_hash
      )

  defp track(release_year, title) do
    Repo.one!(
      from t in Track,
        join: r in Release,
        on: r.id == t.release_id,
        where: r.year == ^release_year and t.title == ^title,
        preload: :recording
    )
  end

  defp drain do
    Oban.drain_queue(queue: :acoustid, with_safety: false, with_recursion: true)
    Oban.drain_queue(queue: :catalogue)
  end

  describe "switched on" do
    setup %{tmp_dir: dir} do
      connect_acoustid()
      root = scan!(dir)

      stub_acoustid(%{
        Base.encode16(hash(root, "cd/1.flac")) => {0.97, [@madness]},
        Base.encode16(hash(root, "cd/2.flac")) => {0.95, [@fisheye]},
        Base.encode16(hash(root, "hwp/1.flac")) => {0.93, [@madness_live]},
        # Two recordings: doubtful.
        Base.encode16(hash(root, "hwp/2.flac")) => {0.96, [@madness, @madness_live]}
      })

      drain()
      %{root: root, editor: scope_fixture(:editor)}
    end

    test "a sure match joins the CD's and the web download's Tracks to one Recording" do
      cd = track(2010, "Fisheye")
      web = track(2024, "Fisheye")
      assert cd.recording_id == web.recording_id
      assert cd.recording.musicbrainz_id == @fisheye

      # The studio and live versions stay apart (ADR-0003).
      studio = track(2010, "The Madness and the Damage Done")

      live =
        Repo.get_by!(Track,
          title: "The Madness and the Damage Done",
          release_id: Repo.get_by!(Release, title: "Blackjazz Live at the Heavy Water Plant").id
        )
        |> Repo.preload(:recording)

      assert studio.recording.musicbrainz_id == @madness
      assert live.recording.musicbrainz_id == @madness_live

      # One recording per Track, none left over.
      assert Repo.aggregate(Recording, :count) == 5
    end

    test "doubtful and unknown audio identifies nothing", %{root: root} do
      exit_sun = Repo.get_by!(Track, title: "Exit Sun") |> Repo.preload(:recording)
      assert exit_sun.recording.musicbrainz_id == nil

      assert %{outcome: :doubtful, alternatives: alternatives} =
               Repo.get_by!(Fingerprint, audio_hash: hash(root, "hwp/2.flac"))

      assert Enum.map(alternatives, & &1["recording_id"]) |> Enum.sort() ==
               Enum.sort([@madness, @madness_live])

      intro = Repo.get_by!(Track, title: "Intro") |> Repo.preload(:recording)
      assert intro.recording.musicbrainz_id == nil

      assert %{outcome: :unknown, alternatives: []} =
               Repo.get_by!(Fingerprint, audio_hash: hash(root, "london/1.flac"))
    end

    test "an Editor confirms a doubtful match, joining the Track to that Recording", %{
      root: root,
      editor: editor
    } do
      print = Repo.get_by!(Fingerprint, audio_hash: hash(root, "hwp/2.flac"))
      assert %{doubtful: %{count: 1}} = AcoustID.attention(editor)
      assert %{doubtful: %{count: 0}} = AcoustID.attention(scope_fixture(:viewer))

      {:ok, _} = AcoustID.confirm(editor, print.id, @madness_live)
      Oban.drain_queue(queue: :catalogue)

      exit_sun = Repo.get_by!(Track, title: "Exit Sun") |> Repo.preload(:recording)
      assert exit_sun.recording.musicbrainz_id == @madness_live

      assert %{outcome: :identified, recording_mbid: @madness_live, alternatives: []} =
               Repo.reload!(print)

      assert %{doubtful: %{count: 0}} = AcoustID.attention(editor)
    end

    test "None of these dismisses the alternatives", %{root: root, editor: editor} do
      print = Repo.get_by!(Fingerprint, audio_hash: hash(root, "hwp/2.flac"))
      assert :ok = AcoustID.dismiss(editor, print.id)
      assert %{dismissed_at: %DateTime{}} = Repo.reload!(print)
      assert %{doubtful: %{count: 0}} = AcoustID.attention(editor)

      exit_sun = Repo.get_by!(Track, title: "Exit Sun") |> Repo.preload(:recording)
      assert exit_sun.recording.musicbrainz_id == nil
    end

    test "each audio is fingerprinted once, shared by its copies", %{tmp_dir: dir} do
      assert Repo.aggregate(Fingerprint, :count) == 5
      fingerprinted = for {:fingerprinted, path} <- flush(), do: path
      assert length(fingerprinted) == 5

      # Cataloguing again asks nothing more.
      Catalogue.resume()
      drain()
      assert flush() == []
      assert %{identified: 3, looked_up: 5} = AcoustID.status()
      assert File.dir?(dir)
    end

    test "the recording and AcoustID IDs are suggested per Track and written through the preview",
         %{editor: editor, root: root} do
      cd = Repo.get_by!(Release, title: "Blackjazz", year: 2010)

      assert [%{field: :track_ids, kind: :gap, sources: ["acoustid"], tracks: tracks}] =
               Suggestions.for_release(cd)

      assert map_size(tracks) == 2

      {:ok, full} = Catalogue.get_release(editor, cd.id)
      edits = Suggestions.track_edits(full, [:track_ids])
      {:ok, plan} = Tagging.plan(editor, full, %{release: %{}, tracks: edits})
      {:ok, _} = Tagging.create_change(editor, full, plan)
      Oban.drain_queue(queue: :tags)

      {:ok, %{tags: tags}} = Mutagen.read(Path.join(root.path, "cd/2.flac"))
      tags = Map.new(tags, fn {k, v} -> {String.downcase(k), v} end)
      assert tags["musicbrainz_trackid"] == [@fisheye]
      assert [_acoustid] = tags["acoustid_id"]

      Oban.drain_queue(queue: :catalogue)
      assert Suggestions.for_release(Repo.reload!(cd)) == []
    end
  end

  test "a refused key is noted and the work waits", %{tmp_dir: dir} do
    Application.put_env(:cantella, :acoustid_key, "wrong")
    on_exit(fn -> Application.delete_env(:cantella, :acoustid_key) end)
    scan!(dir)
    stub_acoustid(%{})

    [sweep] = all_enqueued(queue: :acoustid)
    :ok = perform_job(AcoustID.Worker, sweep.args)
    [job | _] = all_enqueued(queue: :acoustid, args: %{"task" => "identify"})
    assert {:snooze, 300} = perform_job(AcoustID.Worker, job.args)
    assert %{refused: true} = AcoustID.status()
    assert AcoustID.failing?()
  end

  test "a doubtful answer with nothing to show isn't asked for again on every start", %{
    tmp_dir: dir
  } do
    Application.put_env(:cantella, :acoustid_key, "test-key")
    on_exit(fn -> Application.delete_env(:cantella, :acoustid_key) end)
    scan!(dir)
    stub_acoustid(%{})

    [sweep] = all_enqueued(queue: :acoustid)
    :ok = perform_job(AcoustID.Worker, sweep.args)

    print = Repo.one!(from p in Fingerprint, limit: 1)

    print
    |> Ecto.Changeset.change(
      outcome: :doubtful,
      alternatives: [],
      looked_up_at: DateTime.utc_now(:second)
    )
    |> Repo.update!()

    Repo.delete_all(Oban.Job)
    :ok = perform_job(AcoustID.Worker, %{"task" => "sweep"})

    refute Enum.any?(
             all_enqueued(queue: :acoustid, args: %{"task" => "identify"}),
             &(&1.args["fingerprint_id"] == print.id)
           )
  end

  test "switched off, no audio is fingerprinted", %{tmp_dir: dir} do
    scan!(dir)
    refute AcoustID.configured?()
    assert all_enqueued(queue: :acoustid) == []
    assert Repo.aggregate(Fingerprint, :count) == 0
  end

  describe "unplaced files" do
    setup %{tmp_dir: dir} do
      connect_acoustid()
      connect_musicbrainz()
      stub_musicbrainz()

      admin = scope_fixture(:admin)
      music = Path.join(dir, "unplaced")
      File.mkdir_p!(music)

      {:ok, root} =
        Library.create_storage_root(admin, %{
          name: "Loose #{System.unique_integer([:positive])}",
          path: music
        })

      # No album tag: Recording only, then AcoustID identifies it.
      audio_file!(Path.join(music, "fisheye.flac"),
        tags: %{"artist" => "Shining", "title" => "Fisheye"},
        seconds: 0.2
      )

      {:ok, _} = Library.start_scan(admin, root)
      Oban.drain_queue(queue: :scans)
      Oban.drain_queue(queue: :inspect)
      Oban.drain_queue(queue: :catalogue)

      file =
        Repo.one!(
          from f in AudioFile,
            where: f.storage_root_id == ^root.id and f.relative_path == "fisheye.flac"
        )

      assert is_nil(file.track_id)
      assert file.recording_id

      stub_acoustid(%{Base.encode16(file.audio_hash) => {0.97, [@fisheye]}})
      drain()

      print = Repo.get_by!(Fingerprint, audio_hash: file.audio_hash)
      assert print.outcome == :identified
      assert print.recording_mbid == @fisheye

      %{
        root: root,
        audio_file: Repo.reload!(file),
        print: print,
        editor: scope_fixture(:editor)
      }
    end

    test "identified audio with no album waits to be placed on a release", %{
      editor: editor,
      audio_file: audio_file,
      print: print
    } do
      assert is_nil(Repo.reload!(audio_file).track_id)
      assert %{unplaced: %{count: 1}} = AcoustID.attention(editor)
      assert %{unplaced: %{count: 0}} = AcoustID.attention(scope_fixture(:viewer))

      {:ok, rows} = AcoustID.unplaced(editor)
      assert [%{fingerprint: %{id: id}, file: %{id: file_id}}] = rows
      assert id == print.id
      assert file_id == audio_file.id
    end

    test "an Editor places it on a release AcoustID listed", %{
      editor: editor,
      audio_file: audio_file,
      print: print,
      root: root
    } do
      release_mbid = blackjazz_cd()
      assert {:ok, _change} = AcoustID.place(editor, print.id, release_mbid)

      audio_file = Repo.reload!(audio_file) |> Repo.preload(track: :release)
      assert audio_file.track.title == "Fisheye"
      assert audio_file.track.release.title == "Blackjazz"
      assert audio_file.track.recording_id

      recording = Repo.get!(Recording, audio_file.track.recording_id)
      assert recording.musicbrainz_id == @fisheye

      Oban.drain_queue(queue: :tags)
      assert %{unplaced: %{count: 0}} = AcoustID.attention(editor)

      # Matching + MB facts write Picard-complete tags on place.
      {:ok, %{tags: tags}} =
        Cantella.Media.Mutagen.read(Path.join(root.path, audio_file.relative_path))

      fields = Cantella.Catalogue.TagFields.extract(tags)
      assert fields.composer == "Jørgen Munkeby"
      assert fields.language == "eng"
      assert fields.script == "Latn"
    end
  end

  defp flush do
    receive do
      message -> [message | flush()]
    after
      0 -> []
    end
  end
end
