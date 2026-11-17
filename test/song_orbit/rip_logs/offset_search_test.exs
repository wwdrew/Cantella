defmodule SongOrbit.RipLogs.OffsetSearchTest do
  use ExUnit.Case, async: true

  alias SongOrbit.RipLogs.{Checksums, OffsetSearch}

  @lens [30_000, 25_000, 40_000]

  setup do
    pcms = Enum.map(@lens, &:crypto.strong_rand_bytes(&1 * 4))

    tracks =
      for pcm <- pcms do
        <<a::binary-size(1001), b::binary>> = pcm

        OffsetSearch.new(div(byte_size(pcm), 4))
        |> OffsetSearch.update(a)
        |> OffsetSearch.update(b)
        |> OffsetSearch.finish()
      end

    %{pcms: pcms, tracks: tracks}
  end

  # Each track's CTDB window cut straight from the whole disc, shifted by k.
  defp direct(pcms, k) do
    disc = IO.iodata_to_binary(pcms)
    total = Enum.sum(@lens)
    starts = Enum.scan([0 | Enum.drop(@lens, -1)], &(&1 + &2))

    for {{len, start}, i} <- Enum.with_index(Enum.zip(@lens, starts), 1) do
      from = if i == 1, do: 5880, else: 0
      to = if i == 3, do: len - 5880 - rem(total, 5880), else: len
      x = start + from + k

      binary_part(disc, x * 4, (to - from) * 4)
      |> :erlang.crc32()
      |> Integer.to_string(16)
      |> String.pad_leading(8, "0")
    end
  end

  test "a shifted window's CRC, worked out from each track's ends, is the disc's own",
       %{pcms: pcms, tracks: tracks} do
    for k <- [-2940, -1500, -6, -1, 1, 6, 667, 2940] do
      assert OffsetSearch.shifted(tracks, k) == direct(pcms, k), "offset #{k}"
    end
  end

  test "unshifted, the same CRC Checksums gives", %{pcms: pcms} do
    total = Enum.sum(@lens)

    ours =
      for {{pcm, len}, i} <- Enum.with_index(Enum.zip(pcms, @lens), 1) do
        Checksums.new(len, i == 1, i == 3, total) |> Checksums.update(pcm) |> Checksums.finish()
      end
      |> Enum.map(& &1["ctdb_crc"])

    assert ours == direct(pcms, 0)
  end

  test "finds the offset an entry was ripped at; a chance match on one track doesn't count",
       %{pcms: pcms, tracks: tracks} do
    assert OffsetSearch.best_offset(tracks, direct(pcms, -420)) == {-420, 3}
    assert OffsetSearch.best_offset(tracks, ["0", "0", "0"]) == nil

    [one | _] = direct(pcms, 30)
    assert OffsetSearch.best_offset(tracks, [one, "0", "0"]) == nil
  end
end
