defmodule SongOrbit.ReplayGainTest do
  # Scans and measures real files made with ffmpeg; Settings are app-wide.
  use SongOrbit.DataCase, async: false
  use Oban.Testing, repo: SongOrbit.Repo

  import SongOrbit.AccountsFixtures

  alias SongOrbit.{Library, Repo, ReplayGain}
  alias SongOrbit.Catalogue.Release
  alias SongOrbit.Media.Mutagen
  alias SongOrbit.ReplayGain.{Measure, Tags, Worker}
  alias SongOrbit.Tagging.{Revert, TagChange}

  @moduletag :tmp_dir

  # A stereo 997 Hz tone `db` below full scale: its loudness is close to
  # `db` LUFS, and its true peak close to that level.
  defp tone!(path, db, seconds, tags \\ %{}) do
    File.mkdir_p!(Path.dirname(path))
    metadata = Enum.flat_map(tags, fn {k, v} -> ["-metadata", "#{k}=#{v}"] end)

    args =
      ~w(-nostdin -v error -y -f lavfi -i) ++
        [
          "aevalsrc=#{:math.pow(10, db / 20)}*sin(2*PI*997*t)|#{:math.pow(10, db / 20)}*sin(2*PI*997*t):s=44100:d=#{seconds}"
        ] ++
        metadata ++ [path]

    {_, 0} = System.cmd("ffmpeg", args, stderr_to_stdout: true)
    path
  end

  test "each file's loudness and true peak, and the album's over all of them", %{tmp_dir: dir} do
    loud = tone!(Path.join(dir, "loud.flac"), -10, 4)
    quiet = tone!(Path.join(dir, "quiet.flac"), -30, 4)

    assert {:ok, %{tracks: [l, q], album: album}} = Measure.album("ffmpeg", [loud, quiet])

    assert_in_delta l.lufs, -10, 1.0
    assert_in_delta q.lufs, -30, 1.0
    # EBU R128's gate leaves out what's over 10 LU below the album's
    # level, so the quiet track doesn't drag the album down: a quiet
    # interlude doesn't make a loud album louder.
    assert_in_delta album.lufs, l.lufs, 0.5
    assert_in_delta l.peak, :math.pow(10, -10 / 20), 0.02
    assert album.peak == l.peak

    assert_in_delta ReplayGain.gain(l.lufs), -8, 1.0
  end

  test "a file ffmpeg can't read is an error, not a crash", %{tmp_dir: dir} do
    bad = Path.join(dir, "bad.flac")
    File.write!(bad, "not audio")
    assert {:error, message} = Measure.album("ffmpeg", [bad])
    assert is_binary(message)
  end

  describe "Releases" do
    setup %{tmp_dir: dir} do
      admin = scope_fixture(:admin)
      music = Path.join(dir, "music")

      for {n, db} <- [{1, -10}, {2, -14}] do
        tone!(Path.join([music, "Blackjazz", "0#{n}.flac"]), db, 3, %{
          "artist" => "Shining",
          "album" => "Blackjazz",
          "title" => "T#{n}",
          "track" => "#{n}"
        })
      end

      tone!(Path.join([music, "Blackjazz MP3", "01.mp3"]), -12, 3, %{
        "artist" => "Shining",
        "album" => "Blackjazz",
        "title" => "T1",
        "track" => "1"
      })

      {:ok, root} = Library.create_storage_root(admin, %{name: "Music", path: music})
      {:ok, _} = Library.start_scan(admin, root)
      Oban.drain_queue(queue: :scans)
      Oban.drain_queue(queue: :inspect)
      Oban.drain_queue(queue: :catalogue)

      %{admin: admin, release: Repo.get_by!(Release, title: "Blackjazz")}
    end

    test "measured per kind of file, the album being every track of that kind", %{
      release: release
    } do
      :ok = ReplayGain.perform(%{"task" => "sweep"})
      assert_enqueued(worker: Worker, args: %{"task" => "measure", "release_id" => release.id})
      assert %{success: _, failure: 0} = Oban.drain_queue(queue: :replaygain)

      sets = ReplayGain.for_release(release.id) |> Map.new(&{&1.kind, &1})
      assert %{"flac/flac" => flac, "mp3/mp3" => mp3} = sets

      assert map_size(flac.files) == 2
      assert %{tracks: 2, release_tracks: 2, error: nil} = flac
      assert_in_delta flac.album_lufs, -11.5, 1.5

      # The MP3s are a set of their own, and incomplete.
      assert map_size(mp3.files) == 1
      assert %{tracks: 1, release_tracks: 2} = mp3

      file = Repo.get!(SongOrbit.Library.AudioFile, hd(Map.keys(flac.files)))
      assert %{set: %{id: id}, track: %{"lufs" => _, "peak" => _}} = ReplayGain.for_file(file)
      assert id == flac.id
    end

    test "measured again only when the audio changes, or when asked", %{release: release} do
      :ok = ReplayGain.measure(release.id)
      [first | _] = ReplayGain.for_release(release.id)

      :ok = ReplayGain.perform(%{"task" => "sweep"})
      refute_enqueued(worker: Worker, args: %{"task" => "measure"})

      :ok = ReplayGain.measure(release.id, force: true)
      assert Enum.any?(ReplayGain.for_release(release.id), &(&1.id == first.id))
    end

    test "switched off, nothing is measured", %{admin: admin} do
      :ok = ReplayGain.set_enabled(admin, false)
      :ok = ReplayGain.perform(%{"task" => "sweep"})
      refute_enqueued(worker: Worker, args: %{"task" => "measure"})
      :ok = ReplayGain.set_enabled(admin, true)
    end
  end

  describe "tags" do
    test "read in any spelling, ReplayGain 1 recognised, Opus's R128 as ReplayGain 2.0" do
      assert %{track_gain: -8.1, album_gain: -7.5, track_peak: 0.99, version: 2} =
               Tags.read(%{
                 format: :flac,
                 tags: %{
                   "replaygain_track_gain" => ["-8.10 dB"],
                   "REPLAYGAIN_ALBUM_GAIN" => ["-7.50 dB"],
                   "REPLAYGAIN_TRACK_PEAK" => ["0.990000"]
                 }
               })

      assert %{track_gain: 2.0, version: 1} =
               Tags.read(%{
                 format: :mp3,
                 tags: %{
                   "TXXX:replaygain_track_gain" => ["+2.00 dB"],
                   "TXXX:REPLAYGAIN_REFERENCE_LOUDNESS" => ["89.0 dB"]
                 }
               })

      # −3 dB against −23 LUFS is +2 dB against −18.
      assert %{track_gain: 2.0, album_gain: nil} =
               Tags.read(%{format: :opus, tags: %{"R128_TRACK_GAIN" => ["-768"]}})
    end

    test "written in each format's spelling, old spellings deleted" do
      track = %{"lufs" => -5.0, "peak" => 1.06}
      album = %{lufs: -6.0, peak: 1.07}

      assert %{set: set, delete: ["replaygain_track_gain"]} =
               Tags.write(
                 %{format: :flac, tags: %{"replaygain_track_gain" => ["-1 dB"]}},
                 track,
                 album
               )

      assert set == %{
               "REPLAYGAIN_TRACK_GAIN" => ["-13.00 dB"],
               "REPLAYGAIN_TRACK_PEAK" => ["1.060000"],
               "REPLAYGAIN_ALBUM_GAIN" => ["-12.00 dB"],
               "REPLAYGAIN_ALBUM_PEAK" => ["1.070000"],
               "REPLAYGAIN_REFERENCE_LOUDNESS" => ["-18.00 LUFS"]
             }

      assert %{set: %{"TXXX:REPLAYGAIN_TRACK_GAIN" => ["-13.00 dB"]}} =
               Tags.write(%{format: :mp3, tags: %{}}, track, album)

      assert %{set: %{"----:com.apple.iTunes:replaygain_album_gain" => ["-12.00 dB"]}} =
               Tags.write(%{format: :m4a, tags: %{}}, track, album)

      # −23 − (−5) = −18 dB, in 1/256 dB.
      assert %{
               set: %{"R128_TRACK_GAIN" => ["-4608"], "R128_ALBUM_GAIN" => ["-4352"]},
               delete: ["REPLAYGAIN_TRACK_GAIN"]
             } =
               Tags.write(
                 %{format: :opus, tags: %{"REPLAYGAIN_TRACK_GAIN" => ["-1 dB"]}},
                 track,
                 album
               )
    end
  end

  describe "Sound Check" do
    test "encoded as beets' mediafile encodes it, and read back" do
      # mediafile's _sc_encode(-8.10, 0.998962)
      assert Tags.soundcheck(-8.10, 0.998962) ==
               " 00001939 00001939 00003F0D 00003F0D 00000000 00000000 00007FDD 00007FDD 00000000 00000000"

      assert_in_delta Tags.soundcheck_gain(Tags.soundcheck(-8.10, 0.998962)), -8.10, 0.01
      # Loud enough to hit Apple's cap.
      assert Tags.soundcheck(-40.0, 1.0) =~ ~r/^ 0000FFFE 0000FFFE 0000FFFE/
    end

    test "written to AAC and ALAC only, and only when switched on" do
      track = %{"lufs" => -10.0, "peak" => 1.0}
      album = %{lufs: -10.0, peak: 1.0}

      assert %{set: %{"----:com.apple.iTunes:iTunNORM" => [_]}} =
               Tags.write(%{format: :m4a, tags: %{}}, track, album, soundcheck: true)

      refute Map.has_key?(
               Tags.write(%{format: :m4a, tags: %{}}, track, album, soundcheck: false).set,
               "----:com.apple.iTunes:iTunNORM"
             )

      refute Map.has_key?(
               Tags.write(%{format: :flac, tags: %{}}, track, album, soundcheck: true).set,
               "----:com.apple.iTunes:iTunNORM"
             )

      # Another tool's lower-case spelling is replaced.
      assert %{delete: ["----:com.apple.iTunes:itunnorm"]} =
               Tags.write(
                 %{format: :m4a, tags: %{"----:com.apple.iTunes:itunnorm" => [" 0 0"]}},
                 track,
                 album,
                 soundcheck: true
               )
    end

    test "an AAC file with ReplayGain but no Sound Check is missing it; with it, up to date", %{
      tmp_dir: _dir
    } do
      set = %SongOrbit.ReplayGain.Set{
        files: %{"f" => %{"lufs" => -10.0, "peak" => 1.0}},
        album_lufs: -10.0,
        album_peak: 1.0
      }

      rg = %{
        "----:com.apple.iTunes:replaygain_track_gain" => ["-8.00 dB"],
        "----:com.apple.iTunes:replaygain_album_gain" => ["-8.00 dB"]
      }

      file = %SongOrbit.Library.AudioFile{id: "f", format: :m4a, tags: rg}
      assert %{status: :missing} = ReplayGain.compare(set, [file])

      sc = %{"----:com.apple.iTunes:iTunNORM" => [Tags.soundcheck(-8.0, 1.0)]}
      assert %{status: :current} = ReplayGain.compare(set, [%{file | tags: Map.merge(rg, sc)}])

      off = %{"----:com.apple.iTunes:iTunNORM" => [Tags.soundcheck(-2.0, 1.0)]}
      assert %{status: :outdated} = ReplayGain.compare(set, [%{file | tags: Map.merge(rg, off)}])
    end
  end

  describe "writing" do
    setup %{tmp_dir: dir} do
      admin = scope_fixture(:admin)
      music = Path.join(dir, "music")

      for {n, db} <- [{1, -10}, {2, -14}] do
        tone!(Path.join([music, "Blackjazz", "0#{n}.flac"]), db, 3, %{
          "artist" => "Shining",
          "album" => "Blackjazz",
          "title" => "T#{n}",
          "track" => "#{n}"
        })
      end

      tone!(Path.join([music, "Cowboys", "01.mp3"]), -12, 3, %{
        "artist" => "Pantera",
        "album" => "Cowboys from Hell",
        "title" => "Cowboys from Hell",
        "track" => "1",
        "TXXX:REPLAYGAIN_TRACK_GAIN" => "-1.00 dB"
      })

      {:ok, root} = Library.create_storage_root(admin, %{name: "Music", path: music})
      {:ok, _} = Library.start_scan(admin, root)
      Oban.drain_queue(queue: :scans)
      Oban.drain_queue(queue: :inspect)
      Oban.drain_queue(queue: :catalogue)

      blackjazz = Repo.get_by!(Release, title: "Blackjazz")
      cowboys = Repo.get_by!(Release, title: "Cowboys from Hell")
      :ok = ReplayGain.measure(blackjazz.id)
      :ok = ReplayGain.measure(cowboys.id)

      %{editor: scope_fixture(:editor), music: music, blackjazz: blackjazz, cowboys: cowboys}
    end

    test "missing ReplayGain is listed, written as a Tag Change, then up to date; undo takes it off",
         %{editor: editor, music: music, blackjazz: blackjazz} do
      assert [%{status: :missing}] = ReplayGain.compared(blackjazz.id)
      assert blackjazz.id in Enum.map(ReplayGain.attention().missing, & &1.id)

      :ok = ReplayGain.write(editor, [blackjazz.id])
      Oban.drain_queue(queue: :tags, with_safety: false)

      path = Path.join([music, "Blackjazz", "01.flac"])
      {:ok, %{tags: tags}} = Mutagen.read(path)
      [gain] = tags["REPLAYGAIN_TRACK_GAIN"]
      assert gain =~ ~r/^-?\d+\.\d\d dB$/
      assert tags["REPLAYGAIN_REFERENCE_LOUDNESS"] == ["-18.00 LUFS"]

      assert tags["REPLAYGAIN_ALBUM_GAIN"] ==
               Mutagen.read(Path.join([music, "Blackjazz", "02.flac"]))
               |> elem(1)
               |> Map.get(:tags)
               |> Map.get("REPLAYGAIN_ALBUM_GAIN")

      assert [%{status: :current}] = ReplayGain.compared(blackjazz.id)
      refute blackjazz.id in Enum.map(ReplayGain.attention().missing, & &1.id)

      change = Repo.get_by!(TagChange, kind: :replaygain)
      {:ok, undo} = Revert.plan(editor, {:change, change.id}, {:undo, change.id})
      {:ok, _} = Revert.create(editor, {:change, change.id}, undo)
      Oban.drain_queue(queue: :tags, with_safety: false)

      {:ok, %{tags: tags}} = Mutagen.read(path)
      refute Map.has_key?(tags, "REPLAYGAIN_TRACK_GAIN")
      assert [%{status: :missing}] = ReplayGain.compared(blackjazz.id)
    end

    test "half there is missing; an MP3 gets TXXX frames", %{
      editor: editor,
      music: music,
      cowboys: cowboys
    } do
      # Track gain alone, no album gain.
      assert [%{status: :missing}] = ReplayGain.compared(cowboys.id)

      :ok = ReplayGain.write(editor, [cowboys.id])
      Oban.drain_queue(queue: :tags, with_safety: false)

      {:ok, %{tags: tags}} = Mutagen.read(Path.join([music, "Cowboys", "01.mp3"]))
      assert [_] = tags["TXXX:REPLAYGAIN_TRACK_GAIN"]
      assert [_] = tags["TXXX:REPLAYGAIN_ALBUM_PEAK"]
      assert [%{status: :current}] = ReplayGain.compared(cowboys.id)
    end
  end
end
