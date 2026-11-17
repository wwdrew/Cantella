defmodule SongOrbit.RipLogs.OffsetSearch do
  @moduledoc """
  CTDB entries ripped with a different drive offset (#108). CTDB keeps one
  entry per pressing *and* offset; CUETools checks a rip against each
  entry at every offset within half a stride (±2940 samples) and reports
  a match "with offset N". So does this.

  A track's CTDB CRC at offset k covers the disc's audio shifted by k
  samples, so it spills into the neighbouring track. Rather than decode
  once per offset, each track is decoded once, keeping the CRC of its
  first m samples for every m near its start and its end; CRC32's
  linearity (`:erlang.crc32_combine/3`) then gives the CRC of any range
  whose ends fall there, and so of each shifted window.
  """

  import Bitwise

  @stride 5880
  @reach div(@stride, 2)
  # Near the start: a first track's excluded stride, plus the reach.
  @head @stride + @reach
  # Near the end: a last track's exclusion (up to two strides), plus the reach.
  @tail 2 * @stride + @reach

  ## Prefix CRCs

  @doc """
  Starts reading a track `samples` long: the CRC of its first m samples
  is kept for every m within `@head` of its start or `@tail` of its end.
  """
  def new(samples) do
    %{len: samples, index: 0, crc: 0, rest: <<>>, prefix: %{0 => 0}}
  end

  @doc "Adds the next bytes of PCM."
  def update(state, bytes) do
    data = state.rest <> bytes
    whole = byte_size(data) - rem(byte_size(data), 4)
    <<chunk::binary-size(whole), rest::binary>> = data
    %{feed(state, chunk) | rest: rest}
  end

  defp feed(state, <<>>), do: state

  defp feed(%{index: i, len: len} = state, chunk) do
    count = div(byte_size(chunk), 4)

    # Samples from here on that need no prefix kept, taken in one go.
    plain =
      cond do
        i < @head -> 0
        i < len - @tail -> min(count, len - @tail - i)
        true -> 0
      end

    if plain > 0 do
      <<run::binary-size(plain * 4), more::binary>> = chunk
      crc = :erlang.crc32(state.crc, run)
      # Where the kept prefixes near the end begin.
      prefix = Map.put(state.prefix, i + plain, crc)
      feed(%{state | crc: crc, index: i + plain, prefix: prefix}, more)
    else
      <<sample::binary-4, more::binary>> = chunk
      crc = :erlang.crc32(state.crc, sample)
      feed(%{state | crc: crc, index: i + 1, prefix: Map.put(state.prefix, i + 1, crc)}, more)
    end
  end

  @doc "The track as read: its length and kept prefix CRCs."
  def finish(state), do: %{len: state.index, prefix: state.prefix}

  ## Ranges

  # The CRC of samples [x, y) of one track, from the prefixes at x and y;
  # :error for a range there's no telling (a track shorter than CTDB's
  # exclusions, which no real CD track is).
  defp range(_track, x, y) when x < 0 or y < x, do: :error

  defp range(%{prefix: prefix}, x, y) do
    with px when is_integer(px) <- Map.get(prefix, x),
         py when is_integer(py) <- Map.get(prefix, y) do
      bytes = (y - x) * 4

      {:ok,
       bxor(bxor(py, :erlang.crc32_combine(px, 0, bytes)), :erlang.crc32_combine(0, 0, bytes))}
    else
      _ -> :error
    end
  end

  defp join({crc_a, len_a}, {crc_b, len_b}),
    do: {:erlang.crc32_combine(crc_a, crc_b, len_b * 4), len_a + len_b}

  @doc """
  Each track's CTDB CRC with the disc shifted by `k` samples (k ≠ 0, |k|
  ≤ 2940), as uppercase hex; nil for a track it can't be worked out for.
  `tracks` are the disc's tracks in order, each `finish/1`'s result.
  """
  def shifted(tracks, k) do
    disc = tracks |> Enum.map(& &1.len) |> Enum.sum()
    n = length(tracks)
    indexed = tracks |> Enum.with_index(1) |> Map.new(fn {t, i} -> {i, t} end)

    for {track, i} <- Enum.with_index(tracks, 1) do
      from = if i == 1, do: @stride, else: 0
      to = if i == n, do: track.len - @stride - rem(disc, @stride), else: track.len

      pieces =
        cond do
          # Later by k: the rest of this track, then the next one's start.
          k > 0 and i < n ->
            [{track, from + k, track.len}, {indexed[i + 1], 0, k}]

          k > 0 ->
            [{track, from + k, to + k}]

          # Earlier by k: the previous track's end, then this one's start.
          k < 0 and from == 0 ->
            [{indexed[i - 1], indexed[i - 1].len + k, indexed[i - 1].len}, {track, 0, to + k}]

          k < 0 ->
            [{track, from + k, to + k}]
        end

      pieces
      |> Enum.reduce_while({0, 0}, fn {t, x, y}, acc ->
        case range(t, x, y) do
          {:ok, crc} -> {:cont, join(acc, {crc, y - x})}
          :error -> {:halt, :error}
        end
      end)
      |> case do
        {crc, _} -> crc |> Integer.to_string(16) |> String.pad_leading(8, "0")
        :error -> nil
      end
    end
  end

  @doc """
  The offset at which a CTDB entry matches this rip best, other than 0:
  `{k, matched}` with k and how many tracks match there, or nil when no
  offset matches at least half the tracks (so a chance match on one
  track never counts).
  """
  def best_offset(tracks, track_crcs) do
    n = length(tracks)

    Enum.reduce(-@reach..@reach, nil, fn
      0, best ->
        best

      k, best ->
        matched =
          tracks
          |> shifted(k)
          |> Enum.zip(track_crcs)
          |> Enum.count(fn {ours, theirs} -> ours && ours == theirs end)

        if matched * 2 >= n and matched > 0 and (is_nil(best) or matched > elem(best, 1)),
          do: {k, matched},
          else: best
    end)
  end
end
