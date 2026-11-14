defmodule SongOrbit.Media.FFprobeTest do
  use ExUnit.Case, async: true

  import SongOrbit.AudioFixtures

  alias SongOrbit.Media.FFprobe

  @moduletag :tmp_dir

  test "reads technical info for each format", %{tmp_dir: dir} do
    assert {:ok, %{codec: "flac", sample_rate: 8000, channels: 1, bit_depth: 16} = flac} =
             FFprobe.probe(audio_file!(Path.join(dir, "a.flac")))

    assert flac.duration_ms in 40..60

    assert {:ok, %{codec: "mp3", bitrate: bitrate, bit_depth: nil}} =
             FFprobe.probe(audio_file!(Path.join(dir, "a.mp3")))

    assert bitrate > 0

    assert {:ok, %{codec: "aac", container: "mov,mp4,m4a,3gp,3g2,mj2"}} =
             FFprobe.probe(audio_file!(Path.join(dir, "a.m4a")))
  end

  test "reports a file that isn't audio", %{tmp_dir: dir} do
    garbage = Path.join(dir, "garbage.flac")
    File.write!(garbage, "not audio at all")
    assert {:error, message} = FFprobe.probe(garbage)
    assert message =~ ~r/Invalid data|No readable audio stream/
    assert {:error, _} = FFprobe.probe(Path.join(dir, "missing.flac"))
  end
end
