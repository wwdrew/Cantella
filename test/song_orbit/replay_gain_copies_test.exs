defmodule SongOrbit.ReplayGainCopiesTest do
  # Converts, scans and measures real files with ffmpeg and mutagen.
  use SongOrbit.DataCase, async: false

  import SongOrbit.AccountsFixtures

  alias SongOrbit.{Conversion, Library, Repo, ReplayGain}
  alias SongOrbit.Catalogue.Release
  alias SongOrbit.Conversion.CopyFile
  alias SongOrbit.Media.Mutagen
  alias SongOrbit.Tagging.TagChange

  @moduletag :tmp_dir

  defp tone!(path, db, tags) do
    File.mkdir_p!(Path.dirname(path))
    a = :math.pow(10, db / 20)
    metadata = Enum.flat_map(tags, fn {k, v} -> ["-metadata", "#{k}=#{v}"] end)

    args =
      ~w(-nostdin -v error -y -f lavfi -i) ++
        ["aevalsrc=#{a}*sin(2*PI*997*t)|#{a}*sin(2*PI*997*t):s=44100:d=3"] ++ metadata ++ [path]

    {_, 0} = System.cmd("ffmpeg", args, stderr_to_stdout: true)
  end

  defp drain_scan do
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)
  end

  setup %{tmp_dir: dir} do
    SongOrbit.Conversion.Ffmpeg.forget()
    admin = scope_fixture(:admin)
    music = Path.join(dir, "music")
    phone = Path.join(dir, "phone")
    File.mkdir_p!(phone)

    for {n, db} <- [{1, -10}, {2, -14}] do
      tone!(Path.join([music, "Blackjazz", "0#{n}.flac"]), db, %{
        "artist" => "Shining",
        "album_artist" => "Shining",
        "album" => "Blackjazz",
        "title" => "T#{n}",
        "track" => "#{n}"
      })
    end

    {:ok, music_root} = Library.create_storage_root(admin, %{name: "Music", path: music})
    {:ok, phone_root} = Library.create_storage_root(admin, %{name: "Phone", path: phone})
    {:ok, _} = Library.start_scan(admin, music_root)
    drain_scan()

    %{
      editor: scope_fixture(:editor),
      admin: admin,
      phone: phone_root,
      phone_path: phone,
      blackjazz: Repo.get_by!(Release, title: "Blackjazz")
    }
  end

  defp convert!(editor, release, phone, admin) do
    {:ok, plan} = Conversion.plan(editor, release.id, phone.id, "opus")
    {:ok, _} = Conversion.create(editor, release.id, plan)
    Oban.drain_queue(queue: :conversion)
    {:ok, _} = Library.start_scan(admin, phone)
    drain_scan()
    plan
  end

  test "new Copies get ReplayGain measured on their own audio, as part of the Conversion",
       %{editor: editor, admin: admin, phone: phone, phone_path: phone_path, blackjazz: blackjazz} do
    plan = convert!(editor, blackjazz, phone, admin)

    # The sweep after cataloguing measures the new set, and writes it.
    Oban.drain_queue(queue: :replaygain, with_recursion: true)
    Oban.drain_queue(queue: :tags, with_safety: false)

    copy = Path.join(phone_path, hd(plan.files).to)
    {:ok, %{tags: tags}} = Mutagen.read(copy)
    assert [track] = tags["R128_TRACK_GAIN"]
    assert [_] = tags["R128_ALBUM_GAIN"]
    refute Map.has_key?(tags, "REPLAYGAIN_TRACK_GAIN")
    # About −10 LUFS: −23 − (−10) = −13 dB, in 1/256 dB.
    assert_in_delta String.to_integer(track) / 256, -13, 1.0

    change = Repo.get_by!(TagChange, kind: :replaygain)
    assert change.summary == "Blackjazz: ReplayGain for new Copies"
    assert change.user_id == editor.user.id
    refute Repo.exists?(from c in CopyFile, where: c.replaygain_pending)

    # Update Copies has nothing to do, and leaves the Copies' own R128 tags be.
    assert ReplayGain.copies_needing() == []
    [item | _] = SongOrbit.Conversion.Upkeep.copies()
    assert item.state == :current
  end

  test "Update Copies keeps a Copy's own R128 gains" do
    original = %SongOrbit.Library.AudioFile{format: :flac, tags: %{"TITLE" => ["T1"]}}

    copy_tags = %{
      "TITLE" => ["T1"],
      "R128_TRACK_GAIN" => ["-3328"],
      "R128_ALBUM_GAIN" => ["-3500"]
    }

    assert %{delete: delete} =
             SongOrbit.Conversion.Tags.update(original, copy_tags, "vorbis", false)

    refute "R128_TRACK_GAIN" in delete
    refute "R128_ALBUM_GAIN" in delete
  end

  test "Copies made before measuring existed show under Update Copies", %{
    editor: editor,
    admin: admin,
    phone: phone,
    blackjazz: blackjazz
  } do
    :ok = ReplayGain.set_enabled(admin, false)
    convert!(editor, blackjazz, phone, admin)
    Repo.update_all(CopyFile, set: [replaygain_pending: false])
    :ok = ReplayGain.set_enabled(admin, true)

    :ok = ReplayGain.measure(blackjazz.id)
    assert [%{copies: true, status: :missing}] = ReplayGain.copies_needing()
    # Needs attention counts only originals' sets; the FLACs are missing too.
    assert [{%Release{title: "Blackjazz"}, [:missing]}] = ReplayGain.needing()

    :ok = ReplayGain.write(editor, [blackjazz.id], only: :copies)
    Oban.drain_queue(queue: :tags, with_safety: false)
    assert ReplayGain.copies_needing() == []
  end
end
