defmodule SongOrbit.Media.MutagenTest do
  use ExUnit.Case, async: true

  import SongOrbit.AudioFixtures

  alias SongOrbit.Media.Mutagen

  @moduletag :tmp_dir

  setup do
    %{reader: start_supervised!({Mutagen, name: nil})}
  end

  test "reads tags in each format, keyed as mutagen reports them", %{reader: reader, tmp_dir: dir} do
    tags = %{title: "Speed of Life", artist: "David Bowie"}

    flac = audio_file!(Path.join(dir, "a.flac"), tags: tags)
    mp3 = audio_file!(Path.join(dir, "a.mp3"), tags: tags)
    m4a = audio_file!(Path.join(dir, "a.m4a"), tags: tags)

    # ffmpeg writes Vorbis keys in lower case; they're kept as written.
    assert {:ok, %{tag_format: "Vorbis comments", tags: %{"title" => ["Speed of Life"]}}} =
             Mutagen.read(reader, flac)

    assert {:ok,
            %{
              tag_format: "ID3v2.4",
              tags: %{"TIT2" => ["Speed of Life"], "TPE1" => ["David Bowie"]}
            }} =
             Mutagen.read(reader, mp3)

    assert {:ok, %{tag_format: "MP4", tags: %{"©nam" => ["Speed of Life"]}}} =
             Mutagen.read(reader, m4a)
  end

  test "summarises pictures instead of returning their bytes", %{reader: reader, tmp_dir: dir} do
    mp3 = audio_file!(Path.join(dir, "a.mp3"), tags: %{title: "Low"}, cover: true)

    assert {:ok,
            %{pictures: [%{"type" => "Front cover", "mime" => "image/png", "size" => size}]} =
              result} =
             Mutagen.read(reader, mp3)

    assert size > 0
    refute Enum.any?(Map.keys(result.tags), &String.starts_with?(&1, "APIC"))
  end

  test "reports files it can't read without dying", %{reader: reader, tmp_dir: dir} do
    garbage = Path.join(dir, "garbage.flac")
    File.write!(garbage, "not audio at all")

    assert {:error, _} = Mutagen.read(reader, garbage)

    assert {:error, "[Errno 2] No such file" <> _} =
             Mutagen.read(reader, Path.join(dir, "nope.mp3"))

    assert {:ok, "1.48.1"} = Mutagen.version(reader)
  end

  test "restarts Python if it crashes", %{reader: reader} do
    assert {:ok, _} = Mutagen.version(reader)
    {:os_pid, os_pid} = Port.info(:sys.get_state(reader).port, :os_pid)
    System.cmd("kill", ["-9", to_string(os_pid)])
    wait_until(fn -> :sys.get_state(reader).port == nil end)

    assert {:ok, _} = Mutagen.version(reader)
  end

  defp wait_until(fun, attempts \\ 100) do
    cond do
      fun.() -> :ok
      attempts == 0 -> flunk("condition never became true")
      true -> Process.sleep(10) && wait_until(fun, attempts - 1)
    end
  end

  test "gives up on a request that takes too long" do
    reader = start_supervised!({Mutagen, name: nil, timeout: 0}, id: :impatient)
    assert {:error, "Timed out reading tags"} = Mutagen.version(reader)
  end
end
