defmodule Cantella.SplitSafetyTest do
  @moduledoc "A split that goes wrong never costs the disc image."
  # The Recycle Bin, ffmpeg setting and Oban's queues are app-wide.
  use Cantella.DataCase, async: false

  import Cantella.AccountsFixtures

  alias Cantella.{Library, Repo, Settings, Splitting}
  alias Cantella.Catalogue.Release
  alias Cantella.Library.{AudioFile, RecycleBin}

  @moduletag :tmp_dir

  @names ["Overkill - Horrorscope.cue", "Overkill - Horrorscope.flac"]

  setup %{tmp_dir: dir} do
    admin = scope_fixture(:admin)
    music = Path.join(dir, "music")
    folder = Path.join(music, "Overkill/Horrorscope")
    File.mkdir_p!(folder)
    image = Path.join(folder, "Overkill - Horrorscope.flac")

    {_, 0} =
      System.cmd(
        "ffmpeg",
        ~w(-v error -y -f lavfi -i anoisesrc=d=6:r=44100 -ac 2 -sample_fmt s16) ++
          ["-metadata", "artist=Overkill", "-metadata", "album=Horrorscope", image]
      )

    File.write!(Path.join(folder, "Overkill - Horrorscope.cue"), """
    PERFORMER "Overkill"
    TITLE "Horrorscope"
    FILE "Overkill - Horrorscope.flac" WAVE
      TRACK 01 AUDIO
        TITLE "Coma"
        INDEX 01 00:00:00
      TRACK 02 AUDIO
        TITLE "Infectious"
        INDEX 01 00:02:00
    """)

    {:ok, root} = Library.create_storage_root(admin, %{name: "Music", path: music})
    {:ok, _} = Library.start_scan(admin, root)
    for queue <- [:scans, :inspect, :catalogue], do: Oban.drain_queue(queue: queue)

    bin = Path.join(dir, "bin")
    :ok = RecycleBin.set_path(admin, bin)

    %{admin: admin, folder: folder, image: image, bytes: File.read!(image), bin: bin, dir: dir}
  end

  # An ffmpeg that splits for real, then does `damage` to the last track.
  defp ffmpeg!(dir, damage) do
    real = System.find_executable("ffmpeg")
    path = Path.join(dir, "ffmpeg-damaging")

    File.write!(path, """
    #!/bin/sh
    "#{real}" "$@" || exit $?
    case "$*" in *filter_complex*) ;; *) exit 0 ;; esac
    for last in "$@"; do :; done
    #{damage}
    """)

    File.chmod!(path, 0o755)
    :ok = Settings.put("conversion_ffmpeg", path)
  end

  defp split(admin) do
    {:ok, release} = Cantella.Catalogue.get_release(admin, Repo.one!(Release).id)
    :ok = Splitting.start(admin, release)
    Oban.drain_queue(queue: :tags)
  end

  defp assert_untouched(%{folder: folder, image: image, bytes: bytes, bin: bin}) do
    assert File.read!(image) == bytes
    assert Enum.sort(File.ls!(folder)) == @names
    assert Path.wildcard(Path.join(bin, "**/*.flac")) == []
    refute Repo.one!(AudioFile).recycled_at
  end

  test "tracks that don't join back into the image are removed, and it stays", context do
    ffmpeg!(context.dir, """
    "#{System.find_executable("ffmpeg")}" -v error -y -i "$last" -af volume=0.5 -sample_fmt s16 "$last.tmp.flac" && mv "$last.tmp.flac" "$last"
    """)

    assert %{discard: 1} = split(context.admin)
    assert_untouched(context)
  end

  test "a track cut off partway keeps the image", context do
    ffmpeg!(context.dir, ~S|head -c 20000 "$last" > "$last.cut" && mv "$last.cut" "$last"|)

    assert %{discard: 1} = split(context.admin)
    assert_untouched(context)
  end

  test "ffmpeg failing halfway leaves nothing behind", context do
    ffmpeg!(context.dir, "echo 'No space left on device' >&2; exit 1")

    assert %{discard: 1} = split(context.admin)
    assert_untouched(context)
  end

  test "half-made tracks from a split cut short are cleared, and it can run again", context do
    staging = Path.join(context.folder, ".cantella-split")
    File.mkdir_p!(staging)
    File.write!(Path.join(staging, "01 - Coma.flac"), "half a file")

    assert %{success: 1} = split(context.admin)

    assert Enum.sort(File.ls!(context.folder)) ==
             ["01 - Coma.flac", "02 - Infectious.flac", "Overkill - Horrorscope.cue"]

    assert Path.wildcard(Path.join(context.bin, "**/*.flac")) != []
  end

  test "a file already under a track's name is never overwritten", context do
    mine = Path.join(context.folder, "01 - Coma.flac")
    {:ok, release} = Cantella.Catalogue.get_release(context.admin, Repo.one!(Release).id)
    :ok = Splitting.start(context.admin, release)
    File.write!(mine, "mine")

    assert %{discard: 1} = Oban.drain_queue(queue: :tags)
    assert File.read!(mine) == "mine"
    assert File.read!(context.image) == context.bytes
  end
end
