defmodule SongOrbit.RipLogs.ChecksumsTest do
  use ExUnit.Case, async: true

  alias SongOrbit.RipLogs.Checksums

  # Ten sectors and seven samples of noise that's the same every run.
  @size (10 * 588 + 7) * 4
  @pcm for(i <- 0..div(@size, 32), into: <<>>, do: :crypto.hash(:sha256, <<i::32>>))
       |> binary_part(0, @size)

  defp checksums(pcm, first, last, chunk) do
    chunks = for <<c::binary-size(chunk) <- pcm>>, do: c
    tail = binary_part(pcm, length(chunks) * chunk, byte_size(pcm) - length(chunks) * chunk)

    Enum.reduce(chunks ++ [tail], Checksums.new(div(byte_size(pcm), 4), first, last), fn c, s ->
      Checksums.update(s, c)
    end)
    |> Checksums.finish()
  end

  # Expected values from a line-for-line transcription of
  # accuraterip-checksum.c (leo-bogert), and zlib's CRC32.
  test "AccurateRip v1 and v2, leaving out the disc's outer five sectors" do
    for {first, last, v1, v2} <- [
          {true, false, "81DE7C52", "824209F9"},
          {false, false, "FBEB2AB5", "FC6F7526"},
          {false, true, "DF36BE39", "DF57B0DA"},
          {true, true, "652A0FD6", "652A45AD"}
        ] do
      assert %{"ar_v1" => ^v1, "ar_v2" => ^v2, "crc" => "4ADF0F3F", "samples" => 5887} =
               checksums(@pcm, first, last, 997)
    end
  end

  test "however the PCM arrives" do
    whole = checksums(@pcm, true, false, @size)
    assert checksums(@pcm, true, false, 3) == whole
    assert checksums(@pcm, true, false, 65_536) == whole
  end
end
