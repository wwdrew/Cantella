# PROTOTYPE — throwaway. Lists the tag keys present in a file (including ones
# we don't understand) so edits by a tool can be checked for silent losses.

defmodule Spike.Inventory do
  alias Spike.Split

  def keys(bin, %{format: :flac, blocks: blocks}) do
    Enum.flat_map(blocks, fn
      {:vorbis_comment, off, len} -> vorbis_keys(binary_part(bin, off + 4, len - 4))
      {:picture, _, _} -> ["<picture>"]
      {:padding, _, _} -> []
      {type, _, _} -> ["<block:#{type}>"]
    end)
  end

  def keys(bin, %{format: :mp3, segments: [{:meta, 0, len} | _]}), do: id3_keys(binary_part(bin, 0, len))
  def keys(_bin, %{format: :mp3}), do: []

  def keys(bin, %{format: :mp4, atoms: atoms}) do
    case for({"moov", off, len, hdr} <- atoms, do: {off + hdr, off + len}) do
      [{from, to}] -> ilst_keys(bin, from, to)
      _ -> []
    end
  end

  # ------------------------------------------------------------ Vorbis comments

  defp vorbis_keys(<<vlen::little-32, _vendor::binary-size(vlen), n::little-32, rest::binary>>) do
    {keys, _} =
      Enum.map_reduce(1..n//1, rest, fn _, <<l::little-32, c::binary-size(l), r::binary>> ->
        [k | _] = String.split(c, "=", parts: 2)
        {String.upcase(k), r}
      end)

    keys
  end

  # ------------------------------------------------------------ ID3v2 frames

  defp id3_keys(<<"ID3", maj, _rev, flags, s::binary-4, rest::binary>>) do
    size = Split.syncsafe(s)
    body = binary_part(rest, 0, min(size, byte_size(rest)))
    body = if Bitwise.band(flags, 0x80) != 0 and maj < 4, do: unsync(body), else: body
    body = skip_ext_header(body, maj, flags)
    ["<id3v2.#{maj}>" | frames(body, maj)]
  end

  defp id3_keys(_), do: []

  defp unsync(b), do: :binary.replace(b, <<0xFF, 0x00>>, <<0xFF>>, [:global])

  defp skip_ext_header(body, 3, flags) when Bitwise.band(flags, 0x40) != 0 do
    <<n::32, rest::binary>> = body
    binary_part(rest, n, byte_size(rest) - n)
  end

  defp skip_ext_header(body, 4, flags) when Bitwise.band(flags, 0x40) != 0 do
    <<s::binary-4, _::binary>> = body
    n = Split.syncsafe(s)
    binary_part(body, n, byte_size(body) - n)
  end

  defp skip_ext_header(body, _, _), do: body

  defp frames(<<0, _::binary>>, _), do: []

  defp frames(<<id::binary-3, size::24, rest::binary>>, 2) when byte_size(rest) >= size do
    <<data::binary-size(size), rest::binary>> = rest
    [frame_key(id, data) | frames(rest, 2)]
  end

  defp frames(<<id::binary-4, s::binary-4, _flags::16, rest::binary>>, maj) when maj in [3, 4] do
    size = if maj == 4, do: Split.syncsafe(s), else: :binary.decode_unsigned(s)

    if size <= byte_size(rest) do
      <<data::binary-size(size), rest::binary>> = rest
      [frame_key(id, data) | frames(rest, maj)]
    else
      ["<truncated>"]
    end
  end

  defp frames(_, _), do: []

  # User-defined frames are distinguished by their description.
  defp frame_key(id, <<enc, data::binary>>) when id in ["TXXX", "TXX", "WXXX", "WXX"],
    do: "#{id}:#{decode_desc(enc, data)}"

  defp frame_key(id, _), do: id

  defp decode_desc(enc, data) when enc in [0, 3], do: data |> :binary.split(<<0>>) |> hd()

  defp decode_desc(_enc, data) do
    case utf16_until_nul(data, <<>>) do
      <<0xFF, 0xFE, r::binary>> -> :unicode.characters_to_binary(r, {:utf16, :little})
      <<0xFE, 0xFF, r::binary>> -> :unicode.characters_to_binary(r, {:utf16, :big})
      r -> :unicode.characters_to_binary(r, {:utf16, :big})
    end
  end

  defp utf16_until_nul(<<0, 0, _::binary>>, acc), do: acc
  defp utf16_until_nul(<<c::binary-2, rest::binary>>, acc), do: utf16_until_nul(rest, acc <> c)
  defp utf16_until_nul(_, acc), do: acc

  # ------------------------------------------------------------ MP4 ilst

  defp ilst_keys(bin, from, to) do
    with {_, uoff, ulen, uh} <- find(bin, from, to, "udta"),
         {_, moff, mlen, mh} <- find(bin, uoff + uh, uoff + ulen, "meta"),
         # meta is a full box: 4 bytes of version/flags before its children
         {_, ioff, ilen, ih} <- find(bin, moff + mh + 4, moff + mlen, "ilst") do
      for {type, off, len, h} <- Split.atoms(bin, ioff + ih, ioff + ilen) do
        if type == "----", do: freeform(bin, off + h, off + len), else: printable(type)
      end
    else
      _ -> []
    end
  end

  defp freeform(bin, from, to) do
    parts =
      for {t, off, len, h} <- Split.atoms(bin, from, to), t in ["mean", "name"],
          do: binary_part(bin, off + h + 4, len - h - 4)

    "----:" <> Enum.join(parts, ":")
  end

  defp printable(<<0xA9, rest::binary>>), do: "©" <> rest
  defp printable(type), do: type

  defp find(bin, from, to, type), do: Enum.find(Split.atoms(bin, from, to), &(elem(&1, 0) == type))
end
