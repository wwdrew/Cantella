# PROTOTYPE — throwaway. Answers: can we split an audio file into
# "audio payload" and "everything else" (the skeleton) by parsing containers
# in pure Elixir, so that a snapshot = skeleton + audio hash restores
# byte-exactly?

defmodule Spike.Split do
  @doc """
  Returns {:ok, %{format, segments, notes}} where segments cover the whole
  file in order as {:meta | :audio, offset, length}.
  """
  def split(bin) do
    cond do
      flac?(bin) -> flac(bin)
      mp4?(bin) -> mp4(bin)
      true -> mp3(bin)
    end
  end

  def audio(bin, %{segments: segs}) do
    for {:audio, off, len} <- segs, into: <<>>, do: binary_part(bin, off, len)
  end

  def audio_hash(bin, split), do: :crypto.hash(:sha256, audio(bin, split))

  def skeleton(bin, %{segments: segs}) do
    for {kind, off, len} <- segs, do: {kind, if(kind == :meta, do: binary_part(bin, off, len), else: len)}
  end

  @doc "Rebuild a file from a skeleton and the audio bytes of some (possibly edited) file."
  def restore(skeleton, audio) do
    {iodata, <<>>} =
      Enum.map_reduce(skeleton, audio, fn
        {:meta, bytes}, rest -> {bytes, rest}
        {:audio, len}, rest -> {binary_part(rest, 0, len), binary_part(rest, len, byte_size(rest) - len)}
      end)

    IO.iodata_to_binary(iodata)
  end

  # ---------------------------------------------------------------- detection

  defp flac?(bin) do
    {off, _} = leading_id3(bin, 0, [])
    match?(<<_::binary-size(off), "fLaC", _::binary>>, bin)
  end

  defp mp4?(<<_::32, "ftyp", _::binary>>), do: true
  defp mp4?(_), do: false

  # ---------------------------------------------------------------- ID3v2 / trailing tags

  # Some files carry more than one leading ID3v2 tag; collect them all.
  defp leading_id3(bin, off, acc) do
    case bin do
      <<_::binary-size(off), "ID3", maj, _rev, flags, s::binary-4, _::binary>> ->
        footer = if maj == 4 and Bitwise.band(flags, 0x10) != 0, do: 10, else: 0
        len = 10 + syncsafe(s) + footer
        leading_id3(bin, off + len, [{:id3v2, maj, off, len} | acc])

      _ ->
        {off, Enum.reverse(acc)}
    end
  end

  def syncsafe(<<0::1, a::7, 0::1, b::7, 0::1, c::7, 0::1, d::7>>),
    do: Bitwise.bsl(a, 21) + Bitwise.bsl(b, 14) + Bitwise.bsl(c, 7) + d

  # Returns {end_of_audio, trailing tag notes}, peeling ID3v1, Lyrics3v2 and APEv2 off the end.
  defp trailing(bin, stop, acc \\ []) do
    cond do
      stop >= 128 and binary_part(bin, stop - 128, 3) == "TAG" ->
        trailing(bin, stop - 128, [:id3v1 | acc])

      stop >= 15 and binary_part(bin, stop - 9, 9) == "LYRICS200" ->
        len = String.to_integer(binary_part(bin, stop - 15, 6)) + 15
        trailing(bin, stop - len, [:lyrics3v2 | acc])

      stop >= 32 and binary_part(bin, stop - 32, 8) == "APETAGEX" ->
        <<_::binary-8, _ver::little-32, size::little-32, _items::little-32, flags::little-32, _::binary>> =
          binary_part(bin, stop - 32, 32)

        header = if Bitwise.band(flags, 0x80000000) != 0, do: 32, else: 0
        trailing(bin, stop - size - header, [:apev2 | acc])

      true ->
        {stop, acc}
    end
  end

  # ---------------------------------------------------------------- MP3

  defp mp3(bin) do
    {start, id3s} = leading_id3(bin, 0, [])
    {stop, tail} = trailing(bin, byte_size(bin))

    {:ok,
     %{
       format: :mp3,
       segments: segs([{:meta, 0, start}, {:audio, start, stop - start}, {:meta, stop, byte_size(bin) - stop}]),
       notes: Enum.map(id3s, fn {:id3v2, maj, _, _} -> :"id3v2.#{maj}" end) ++ tail
     }}
  end

  # ---------------------------------------------------------------- FLAC

  defp flac(bin) do
    {off, id3s} = leading_id3(bin, 0, [])
    {audio_start, blocks} = flac_blocks(bin, off + 4, [])
    {stop, tail} = trailing(bin, byte_size(bin))

    {:ok,
     %{
       format: :flac,
       segments:
         segs([{:meta, 0, audio_start}, {:audio, audio_start, stop - audio_start}, {:meta, stop, byte_size(bin) - stop}]),
       notes: (if id3s == [], do: [], else: [:leading_id3]) ++ tail,
       blocks: blocks
     }}
  end

  @flac_types %{0 => :streaminfo, 1 => :padding, 2 => :application, 3 => :seektable, 4 => :vorbis_comment, 5 => :cuesheet, 6 => :picture}

  defp flac_blocks(bin, off, acc) do
    <<_::binary-size(off), last::1, type::7, len::24, _::binary>> = bin
    acc = [{Map.get(@flac_types, type, type), off, 4 + len} | acc]
    if last == 1, do: {off + 4 + len, Enum.reverse(acc)}, else: flac_blocks(bin, off + 4 + len, acc)
  end

  # ---------------------------------------------------------------- MP4 / M4A

  defp mp4(bin) do
    atoms = atoms(bin, 0, byte_size(bin))

    segments =
      Enum.flat_map(atoms, fn
        {"mdat", off, len, hdr} -> [{:meta, off, hdr}, {:audio, off + hdr, len - hdr}]
        {_, off, len, _} -> [{:meta, off, len}]
      end)

    order = Enum.map(atoms, &elem(&1, 0))
    {:ok, %{format: :mp4, segments: segs(segments), notes: [{:top_level, order}], atoms: atoms}}
  end

  def atoms(bin, off, stop, acc \\ [])
  def atoms(_bin, off, stop, acc) when off >= stop, do: Enum.reverse(acc)

  def atoms(bin, off, stop, acc) do
    {len, hdr, type} =
      case bin do
        <<_::binary-size(off), 1::32, type::binary-4, large::64, _::binary>> -> {large, 16, type}
        <<_::binary-size(off), 0::32, type::binary-4, _::binary>> -> {stop - off, 8, type}
        <<_::binary-size(off), size::32, type::binary-4, _::binary>> -> {size, 8, type}
      end

    atoms(bin, off + len, stop, [{type, off, len, hdr} | acc])
  end

  # Merge adjacent same-kind segments and drop empty ones.
  defp segs(list) do
    list
    |> Enum.reject(fn {_, _, len} -> len == 0 end)
    |> Enum.chunk_while(
      nil,
      fn
        seg, nil -> {:cont, seg}
        {k, _, l2}, {k, o, l} -> {:cont, {k, o, l + l2}}
        seg, prev -> {:cont, prev, seg}
      end,
      fn
        nil -> {:cont, nil}
        prev -> {:cont, prev, nil}
      end
    )
  end
end
