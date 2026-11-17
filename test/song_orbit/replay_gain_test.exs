defmodule SongOrbit.ReplayGainTest do
  # Scans and measures real files made with ffmpeg; Settings are app-wide.
  use SongOrbit.DataCase, async: false
  use Oban.Testing, repo: SongOrbit.Repo

  import SongOrbit.AccountsFixtures

  alias SongOrbit.{Library, Repo, ReplayGain}
  alias SongOrbit.Catalogue.Release
  alias SongOrbit.ReplayGain.{Measure, Worker}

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
end
