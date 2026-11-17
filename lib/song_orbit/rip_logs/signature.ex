defmodule SongOrbit.RipLogs.Signature do
  @moduledoc """
  Whether a log is as its ripper wrote it (#22, decision 4). EAC, XLD and
  whipper sign their logs, each its own way; the methods are public, from
  the MIT-licensed OPSnet log checkers. A log is `:signed` when its
  signature matches, `:edited` when it doesn't, and `:unsigned` when it
  has none (older versions, or the option left off).
  """

  import Bitwise

  alias SongOrbit.RipLogs.Rijndael

  @eac_key Base.decode16!("9378716CF13E4265AE55338E940B376184DA389E50647726B35F6F341EE3EFD9")

  ## EAC

  @doc """
  Splits an EAC log's text into its sessions (a log can have re-rips
  appended), each `{text, signature status}`. Line ends are `\\n`.
  """
  def eac_sessions(text) do
    parts =
      Regex.split(~r/(\n\n==== .* [A-Z0-9]+ ====)/u, text, include_captures: true, trim: true)
      |> Enum.reject(&(String.trim(&1) == ""))

    {signed, unsigned} =
      if length(parts) > 1 do
        pairs = div(length(parts), 2)
        {Enum.take(parts, pairs * 2) |> Enum.chunk_every(2), Enum.drop(parts, pairs * 2)}
      else
        {[], parts}
      end

    sessions =
      signed
      |> Enum.with_index()
      |> Enum.map(fn {[body, line], i} ->
        # Appended sessions start with EAC's separator, which isn't signed.
        {body, separated} =
          if i > 0 do
            case Regex.run(~r/[^-]-{60}[^-]/u, body, return: :index) do
              [{at, len}] ->
                {binary_part(body, 0, at) <>
                   binary_part(body, at + len, byte_size(body) - at - len), true}

              nil ->
                {body, false}
            end
          else
            {body, true}
          end

        [_, claimed] = Regex.run(~r/ ([A-Z0-9]+) ====$/u, line)
        status = if separated and eac_checksum(body) == claimed, do: :signed, else: :edited
        {body, status}
      end)

    sessions ++ Enum.map(unsigned, &{&1, :unsigned})
  end

  @doc "EAC's signature of a log's text: Rijndael-256 in CBC mode over its UTF-16 text, without line ends."
  def eac_checksum(text) do
    plain =
      text
      |> String.replace(["\r", "\n", "﻿", "￾"], "")
      |> :unicode.characters_to_binary(:utf8, {:utf16, :little})

    keys = Rijndael.expand_key(@eac_key)

    for(<<block::binary-32 <- pad(plain, 32)>>, do: block)
    |> Enum.reduce(<<0::256>>, fn block, previous ->
      Rijndael.encrypt(:crypto.exor(previous, block), keys)
    end)
    |> Base.encode16()
  end

  defp pad(bin, size) do
    case rem(byte_size(bin), size) do
      0 -> bin
      r -> bin <> :binary.copy(<<0>>, size - r)
    end
  end

  ## XLD

  @xld_begin "\n-----BEGIN XLD SIGNATURE-----\n"
  @xld_end "\n-----END XLD SIGNATURE-----\n"

  @doc "Whether an XLD log's signature matches its text."
  def xld(text) do
    case String.split(text, @xld_begin, parts: 2) do
      [body, rest] ->
        claimed = rest |> String.split(@xld_end) |> hd() |> String.trim()
        if xld_signature(body) == claimed, do: :signed, else: :edited

      [_] ->
        :unsigned
    end
  end

  @xld_state {0x1D95E3A4, 0x06520EF5, 0x3A9CFB75, 0x6104BCAE, 0x09CEDA82, 0xBA55E60B, 0xEAEC16C6,
              0xEB19AF15}
  @xld_alphabet ~c"0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz._"
  @std_alphabet ~c"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

  @doc "XLD's signature of a log's text: SHA-256 from its own start state, scrambled, in its own base64."
  def xld_signature(text) do
    digest = text |> sha256(@xld_state) |> Base.encode16(case: :lower)
    mapping = Map.new(Enum.zip(@std_alphabet, @xld_alphabet))

    (digest <> "\nVersion=0001")
    |> scramble()
    |> Base.encode64(padding: false)
    |> String.to_charlist()
    |> Enum.map(&Map.fetch!(mapping, &1))
    |> List.to_string()
  end

  @k {0x428A2F98, 0x71374491, 0xB5C0FBCF, 0xE9B5DBA5, 0x3956C25B, 0x59F111F1, 0x923F82A4,
      0xAB1C5ED5, 0xD807AA98, 0x12835B01, 0x243185BE, 0x550C7DC3, 0x72BE5D74, 0x80DEB1FE,
      0x9BDC06A7, 0xC19BF174, 0xE49B69C1, 0xEFBE4786, 0x0FC19DC6, 0x240CA1CC, 0x2DE92C6F,
      0x4A7484AA, 0x5CB0A9DC, 0x76F988DA, 0x983E5152, 0xA831C66D, 0xB00327C8, 0xBF597FC7,
      0xC6E00BF3, 0xD5A79147, 0x06CA6351, 0x14292967, 0x27B70A85, 0x2E1B2138, 0x4D2C6DFC,
      0x53380D13, 0x650A7354, 0x766A0ABB, 0x81C2C92E, 0x92722C85, 0xA2BFE8A1, 0xA81A664B,
      0xC24B8B70, 0xC76C51A3, 0xD192E819, 0xD6990624, 0xF40E3585, 0x106AA070, 0x19A4C116,
      0x1E376C08, 0x2748774C, 0x34B0BCB5, 0x391C0CB3, 0x4ED8AA4A, 0x5B9CCA4F, 0x682E6FF3,
      0x748F82EE, 0x78A5636F, 0x84C87814, 0x8CC70208, 0x90BEFFFA, 0xA4506CEB, 0xBEF9A3F7,
      0xC67178F2}

  @doc false
  # SHA-256 with a given start state; `:crypto` only starts from the standard one.
  def sha256(data, state) do
    bits = bit_size(data)
    zeros = rem(448 - rem(bits + 8, 512) + 512, 512)
    padded = <<data::binary, 0x80, 0::size(zeros), bits::64>>

    state =
      for(<<chunk::binary-64 <- padded>>, do: chunk)
      |> Enum.reduce(Tuple.to_list(state), &compress/2)

    for word <- state, into: <<>>, do: <<word::32>>
  end

  defp compress(chunk, [a, b, c, d, e, f, g, h] = state) do
    w = for <<word::32 <- chunk>>, do: word

    w =
      Enum.reduce(16..63, :array.from_list(w), fn i, w ->
        x = :array.get(i - 15, w)
        y = :array.get(i - 2, w)
        s0 = bxor(bxor(rotr(x, 7), rotr(x, 18)), x >>> 3)
        s1 = bxor(bxor(rotr(y, 17), rotr(y, 19)), y >>> 10)
        :array.set(i, :array.get(i - 16, w) + s0 + :array.get(i - 7, w) + s1 &&& 0xFFFFFFFF, w)
      end)

    {a, b, c, d, e, f, g, h} =
      Enum.reduce(0..63, {a, b, c, d, e, f, g, h}, fn i, {a, b, c, d, e, f, g, h} ->
        s0 = bxor(bxor(rotr(a, 2), rotr(a, 13)), rotr(a, 22))
        maj = bxor(bxor(a &&& b, a &&& c), b &&& c)
        s1 = bxor(bxor(rotr(e, 6), rotr(e, 11)), rotr(e, 25))
        ch = bxor(e &&& f, bnot(e) &&& g)
        t1 = h + s1 + ch + elem(@k, i) + :array.get(i, w)
        t2 = s0 + maj
        {t1 + t2 &&& 0xFFFFFFFF, a, b, c, d + t1 &&& 0xFFFFFFFF, e, f, g}
      end)

    Enum.zip_with(state, [a, b, c, d, e, f, g, h], &(&1 + &2 &&& 0xFFFFFFFF))
  end

  defp rotr(n, k), do: (n >>> k ||| n <<< (32 - k)) &&& 0xFFFFFFFF
  defp rotl(n, k), do: (n <<< k ||| n >>> (32 - k)) &&& 0xFFFFFFFF

  @magic {0x99036946, 0xE99DB8E7, 0xE3AE2FA7, 0x0A339740, 0xF06EB6A9, 0x92FF9B65, 0x028F7873,
          0x9070E316}

  defp scramble(data) do
    aligned = 8 * div(byte_size(data), 8)
    tail = binary_part(data, aligned, byte_size(data) - aligned)
    body = if tail == "", do: data, else: binary_part(data, 0, aligned) <> <<0::64>>

    {blocks, _} =
      for(<<x::32, y::32 <- body>>, do: {x, y})
      |> Enum.map_reduce({0x6479B873, 0x48853AFC}, fn {dx, dy}, {x, y} ->
        {x, y} = Enum.reduce(1..4, {bxor(x, dx), bxor(y, dy)}, fn _, xy -> scramble_round(xy) end)
        {<<x::32, y::32>>, {x, y}}
      end)

    if tail == "" do
      IO.iodata_to_binary(blocks)
    else
      {init, [last]} = Enum.split(blocks, -1)
      IO.iodata_to_binary([init, :crypto.exor(binary_part(last, 0, byte_size(tail)), tail)])
    end
  end

  defp scramble_round(xy) do
    Enum.reduce(0..1, xy, fn i, {x, y} ->
      y = bxor(y, x)
      a = elem(@magic, 4 * i) + y &&& 0xFFFFFFFF
      b = a - 1 + rotl(a, 1) &&& 0xFFFFFFFF
      x = bxor(x, bxor(b, rotl(b, 4)))
      c = elem(@magic, 4 * i + 1) + x &&& 0xFFFFFFFF
      d = c + 1 + rotl(c, 2) &&& 0xFFFFFFFF
      e = elem(@magic, 4 * i + 2) + bxor(d, rotl(d, 8)) &&& 0xFFFFFFFF
      f = rotl(e, 1) - e &&& 0xFFFFFFFF
      y = bxor(y, bxor(x ||| f, rotl(f, 16)))
      g = elem(@magic, 4 * i + 3) + y &&& 0xFFFFFFFF
      x = bxor(x, g + 1 + rotl(g, 2) &&& 0xFFFFFFFF)
      {x, y}
    end)
  end

  ## whipper

  @doc "Whether a whipper log's SHA-256 line matches the text above it."
  def whipper(text) do
    lines = text |> String.trim() |> String.split("\n")

    case Regex.run(~r/^SHA-256 hash: ([A-Za-z0-9]+)$/, List.last(lines)) do
      [_, claimed] ->
        body = lines |> Enum.drop(-1) |> Enum.join("\n")
        digest = :crypto.hash(:sha256, body) |> Base.encode16()
        if digest == String.upcase(claimed), do: :signed, else: :edited

      nil ->
        :unsigned
    end
  end
end
