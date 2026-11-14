defmodule SongOrbitWeb.FormatTest do
  use ExUnit.Case, async: true

  alias SongOrbit.Library.FileType
  alias SongOrbitWeb.Format

  defp type(format, codec, depth \\ nil, rate \\ nil),
    do: FileType.of(%{format: format, codec: codec, bit_depth: depth, sample_rate: rate})

  test "file type labels show resolution only when lossless isn't CD quality" do
    assert Format.file_type(type(:flac, "flac", 16, 44_100)) == "FLAC"
    assert Format.file_type(type(:flac, "flac")) == "FLAC"
    assert Format.file_type(type(:flac, "flac", 24, 96_000)) == "FLAC 24/96"
    assert Format.file_type(type(:flac, "flac", 24, 44_100)) == "FLAC 24/44.1"
    assert Format.file_type(type(:flac, "flac", 16, 48_000)) == "FLAC 16/48"
    assert Format.file_type(type(:m4a, "alac", 24, 48_000)) == "ALAC 24/48"
    assert Format.file_type(type(:m4a, "aac", 16, 44_100)) == "M4A"
    assert Format.file_type(type(:opus, "opus", nil, 48_000)) == "OPUS"
  end

  test "file types order lossless by resolution, then lossy by bitrate" do
    assert FileType.sort([
             {type(:mp3, "mp3"), 192_000},
             {type(:flac, "flac", 16, 44_100), 900_000},
             {type(:m4a, "aac"), 256_000},
             {type(:flac, "flac", 24, 96_000), 2_500_000},
             {type(:m4a, "alac", 16, 44_100), 800_000}
           ])
           |> Enum.map(&Format.file_type/1) == ["FLAC 24/96", "FLAC", "ALAC", "M4A", "MP3"]
  end
end
