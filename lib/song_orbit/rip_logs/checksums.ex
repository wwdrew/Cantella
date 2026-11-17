defmodule SongOrbit.RipLogs.Checksums do
  @moduledoc """
  What a ripper computes over a track's audio (#22, decision 1): the CRC32
  of its PCM (EAC's Copy CRC, XLD's CRC32 hash), the AccurateRip v1
  and v2 checksums, which leave out the disc's first and last five
  sectors, and CTDB's track CRC32, which leaves out its first ten sectors
  and its last ten plus the disc's length beyond a whole ten (CUETools'
  `CDRepair`, with CTDB's stride of 5880 samples). Computed over 16-bit
  stereo PCM, fed in chunks of any size as it's decoded.
  """

  import Bitwise

  # Five sectors of 588 stereo samples.
  @skip 5 * 588
  @stride 10 * 588

  defstruct crc: 0,
            v1: 0,
            v2: 0,
            ctdb: 0,
            index: 1,
            from: 1,
            to: nil,
            ctdb_from: 1,
            ctdb_to: nil,
            rest: <<>>

  @doc """
  Starts checksums for a track `samples` long. `first` and `last` say
  whether it's the disc's first or last track; `disc_samples`, the whole
  disc's audio, decides what CTDB leaves out of its last track.
  """
  def new(samples, first, last, disc_samples \\ nil) do
    %__MODULE__{
      from: if(first, do: @skip, else: 1),
      to: if(last, do: samples - @skip, else: samples),
      ctdb_from: if(first, do: @stride + 1, else: 1),
      ctdb_to:
        if(last, do: samples - @stride - rem(disc_samples || samples, @stride), else: samples)
    }
  end

  @doc "Adds the next bytes of PCM."
  def update(%__MODULE__{} = state, bytes) do
    data = state.rest <> bytes
    whole = byte_size(data) - rem(byte_size(data), 4)
    <<chunk::binary-size(whole), rest::binary>> = data

    {index, v1, v2} = accuraterip(chunk, state.index, state.from, state.to, state.v1, state.v2)

    %{
      state
      | crc: :erlang.crc32(state.crc, chunk),
        ctdb:
          :erlang.crc32(state.ctdb, window(chunk, state.index, state.ctdb_from, state.ctdb_to)),
        v1: v1,
        v2: v2,
        index: index,
        rest: rest
    }
  end

  # The part of a chunk, starting at sample `index`, inside `from..to`.
  defp window(chunk, index, from, to) do
    first = max(from, index)
    last = min(to, index + div(byte_size(chunk), 4) - 1)

    if last < first,
      do: <<>>,
      else: binary_part(chunk, (first - index) * 4, (last - first + 1) * 4)
  end

  # The loop is split so the common case, wholly inside the range, does no
  # range check per sample.
  defp accuraterip(chunk, index, from, to, v1, v2) do
    count = div(byte_size(chunk), 4)
    last = index + count - 1

    if index >= from and last <= to do
      sum(chunk, index, v1, v2)
    else
      for <<s::little-32 <- chunk>>, reduce: {index, v1, v2} do
        {i, v1, v2} ->
          if i >= from and i <= to,
            do: add(i, s, v1, v2),
            else: {i + 1, v1, v2}
      end
    end
  end

  defp sum(chunk, index, v1, v2) do
    for <<s::little-32 <- chunk>>, reduce: {index, v1, v2} do
      {i, v1, v2} -> add(i, s, v1, v2)
    end
  end

  defp add(i, s, v1, v2) do
    p = s * i
    {i + 1, v1 + p &&& 0xFFFFFFFF, v2 + (p &&& 0xFFFFFFFF) + (p >>> 32) &&& 0xFFFFFFFF}
  end

  @doc "The checksums, as the logs write them."
  def finish(%__MODULE__{} = state) do
    %{
      "crc" => hex(state.crc),
      "ar_v1" => hex(state.v1),
      "ar_v2" => hex(state.v2),
      "ctdb_crc" => hex(state.ctdb),
      "samples" => state.index - 1
    }
  end

  defp hex(n), do: n |> Integer.to_string(16) |> String.pad_leading(8, "0")
end
