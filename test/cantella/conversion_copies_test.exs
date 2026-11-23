defmodule Cantella.ConversionCopiesTest do
  # Converts with the real ffmpeg and mutagen, and Settings are app-wide.
  use Cantella.DataCase, async: false

  import Cantella.AccountsFixtures
  import Cantella.AudioFixtures

  alias Cantella.{Conversion, Library, Repo}
  alias Cantella.Catalogue.Release
  alias Cantella.Conversion.CopyFile
  alias Cantella.Media.Mutagen

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    Cantella.Conversion.Ffmpeg.forget()
    admin = scope_fixture(:admin)
    music = Path.join(dir, "music")
    phone = Path.join(dir, "phone")
    File.mkdir_p!(phone)

    for n <- [1, 2] do
      path =
        audio_file!(Path.join([music, "Shining", "Blackjazz", "#{n}.flac"]),
          tags: %{
            "artist" => "Shining",
            "album_artist" => "Shining",
            "album" => "Blackjazz",
            "title" => "T#{n}",
            "track" => "#{n}",
            "MUSICBRAINZ_ALBUMID" => "1c4f8ba6-5e8a-4b8c-9d7e-2b6f7f0b8e01",
            "ISRC" => "NOX00100000#{n}",
            "COMMENT" => "Ripped with EAC",
            "REPLAYGAIN_TRACK_GAIN" => "-8.10 dB"
          },
          seconds: 1 + n / 10
        )

      embed_picture!(path, image!(Path.join(dir, "front.png"), "testsrc", 1200))
    end

    image!(Path.join([music, "Shining", "Blackjazz", "cover.jpg"]), "smptebars", 1400)

    audio_file!(Path.join([music, "Pantera", "Cowboys", "1.mp3"]),
      tags: %{
        "artist" => "Pantera",
        "album_artist" => "Pantera",
        "album" => "Cowboys from Hell",
        "title" => "Cowboys from Hell",
        "track" => "1"
      },
      seconds: 1.5
    )

    {:ok, music_root} = Library.create_storage_root(admin, %{name: "Music", path: music})
    {:ok, phone_root} = Library.create_storage_root(admin, %{name: "Phone", path: phone})
    {:ok, _} = Library.start_scan(admin, music_root)
    drain_scan()

    %{editor: scope_fixture(:editor), phone: phone_root, phone_path: phone}
  end

  defp drain_scan do
    Oban.drain_queue(queue: :scans)
    Oban.drain_queue(queue: :inspect)
    Oban.drain_queue(queue: :catalogue)
  end

  defp release(title), do: Repo.get_by!(Release, title: title)

  test "a FLAC Release becomes AAC Copies with its tags and cover, then is Already converted",
       %{editor: editor, phone: phone, phone_path: phone_path} do
    blackjazz = release("Blackjazz")

    assert {:error, :unauthorized} =
             Conversion.plan(scope_fixture(:viewer), blackjazz.id, phone.id, "aac")

    {:ok, plan} = Conversion.plan(editor, blackjazz.id, phone.id, "aac")
    assert [one, two] = plan.files
    assert one.action == :convert and String.ends_with?(one.to, ".m4a")
    assert two.to =~ "Blackjazz"
    assert plan.bytes > 0
    # ffmpeg stores COMMENT as DESCRIPTION; Profile carries it as the comment.
    assert plan.not_carried == ["REPLAYGAIN_TRACK_GAIN"]
    assert Enum.any?(plan.notices, &(&1 =~ "ReplayGain"))

    {:ok, run} = Conversion.create(editor, blackjazz.id, plan)
    assert %{success: 2} = Oban.drain_queue(queue: :conversion)

    run = Conversion.get_run!(run.id)
    assert run.status == :done
    assert Enum.all?(run.files, &(&1.status == :done))

    copy = Path.join(phone_path, one.to)
    {:ok, %{tags: tags, pictures: [_]}} = Mutagen.read(copy)
    assert tags["©alb"] == ["Blackjazz"]
    assert tags["©cmt"] == ["Ripped with EAC"]
    assert tags["----:com.apple.iTunes:ISRC"] == ["NOX001000001"]
    assert tags["----:com.apple.iTunes:MusicBrainz Album Id"]
    refute Enum.any?(Map.keys(tags), &(&1 =~ ~r/replaygain/i))
    {:ok, [%{type: 3, data: data}]} = Mutagen.pictures(copy)
    %{width: w, height: h} = Cantella.Artwork.Image.measure(data)
    assert max(w, h) == 600
    assert File.exists?(Path.join(Path.dirname(copy), "cover.jpg"))
    refute File.ls!(Path.dirname(copy)) |> Enum.any?(&String.starts_with?(&1, ".cantella"))

    # The Scan finds the Copies, and they're linked to their record.
    assert %{success: 1} = Oban.drain_queue(queue: :conversion)
    drain_scan()
    assert Repo.aggregate(from(c in CopyFile, where: not is_nil(c.audio_file_id)), :count) == 2

    {:ok, again} = Conversion.plan(editor, blackjazz.id, phone.id, "aac")
    assert again.files == []
    assert Enum.all?(again.skipped, &(&1.reason == "Already converted"))
  end

  test "Opus keeps every Vorbis comment but ReplayGain; ALAC keeps ReplayGain too",
       %{editor: editor, phone: phone, phone_path: phone_path} do
    blackjazz = release("Blackjazz")
    {:ok, plan} = Conversion.plan(editor, blackjazz.id, phone.id, "opus")
    assert plan.not_carried == ["REPLAYGAIN_TRACK_GAIN"]
    {:ok, _run} = Conversion.create(editor, blackjazz.id, plan)
    Oban.drain_queue(queue: :conversion)

    {:ok, %{tags: tags}} = Mutagen.read(Path.join(phone_path, hd(plan.files).to))
    assert tags["DESCRIPTION"] == ["Ripped with EAC"]
    assert tags["ISRC"] == ["NOX001000001"]
    refute Map.has_key?(tags, "REPLAYGAIN_TRACK_GAIN")

    {:ok, alac} = Conversion.plan(editor, blackjazz.id, phone.id, "alac")
    assert alac.not_carried == []
    # The Opus Copies' names differ, so ALAC's go beside them.
    {:ok, _run} = Conversion.create(editor, blackjazz.id, alac)
    Oban.drain_queue(queue: :conversion)
    {:ok, %{tags: tags}} = Mutagen.read(Path.join(phone_path, hd(alac.files).to))
    assert tags["----:com.apple.iTunes:replaygain_track_gain"] == ["-8.10 dB"]
  end

  test "lossy files are copied as they are; a name that's taken is never overwritten",
       %{editor: editor, phone: phone, phone_path: phone_path} do
    cowboys = release("Cowboys from Hell")
    {:ok, plan} = Conversion.plan(editor, cowboys.id, phone.id, "aac")
    assert [%{action: :copy, to: to}] = plan.files
    assert String.ends_with?(to, ".mp3")
    assert Enum.any?(plan.notices, &(&1 =~ "copied as they are"))

    # Something turns up at the name before it's made.
    File.mkdir_p!(Path.dirname(Path.join(phone_path, to)))
    File.write!(Path.join(phone_path, to), "mine")
    {:ok, run} = Conversion.create(editor, cowboys.id, plan)
    Oban.drain_queue(queue: :conversion)

    assert File.read!(Path.join(phone_path, to)) == "mine"
    run = Conversion.get_run!(run.id)
    assert run.status == :failed
    assert [%{status: :failed, error: "Something appeared at " <> _}] = run.files

    {:ok, again} = Conversion.plan(editor, cowboys.id, phone.id, "aac")
    assert [%{reason: "Something's already at " <> _}] = again.skipped
  end

  test "a Copy a restart interrupted is queued again at startup", %{editor: editor, phone: phone} do
    blackjazz = release("Blackjazz")
    {:ok, plan} = Conversion.plan(editor, blackjazz.id, phone.id, "aac")
    {:ok, run} = Conversion.create(editor, blackjazz.id, plan)

    # The jobs are lost, as when Cantella stopped mid-way.
    Repo.delete_all(from j in Oban.Job, where: j.queue == "conversion")
    :ok = Conversion.start()
    assert %{success: 2} = Oban.drain_queue(queue: :conversion)
    assert Conversion.get_run!(run.id).status == :done

    # Nothing pending: nothing more is queued.
    :ok = Conversion.start()

    assert Repo.aggregate(
             from(j in Oban.Job, where: j.args["task"] == "copy" and j.state == "available"),
             :count
           ) == 0
  end
end
