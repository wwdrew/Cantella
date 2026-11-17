defmodule SongOrbit.RipLogs.Rijndael do
  @moduledoc """
  Rijndael encryption with a 256-bit block and a 256-bit key, which EAC
  signs its logs with. AES is Rijndael with a 128-bit block only, so
  `:crypto` can't do it. Encryption only; a log's signature never needs
  decrypting.
  """

  import Bitwise

  # The S-box, from the multiplicative inverse in GF(2^8) and the affine
  # transform.
  @sbox (fn ->
           mul = fn a, b ->
             Enum.reduce(0..7, {0, a, b}, fn _, {p, a, b} ->
               p = if (b &&& 1) == 1, do: bxor(p, a), else: p
               a = if (a &&& 0x80) != 0, do: bxor(a <<< 1 &&& 0xFF, 0x1B), else: a <<< 1
               {p, a, b >>> 1}
             end)
             |> elem(0)
           end

           inverse = fn
             0 -> 0
             a -> Enum.find(1..255, &(mul.(a, &1) == 1))
           end

           rotl8 = fn x, n -> (x <<< n ||| x >>> (8 - n)) &&& 0xFF end

           for a <- 0..255 do
             b = inverse.(a)

             b
             |> bxor(rotl8.(b, 1))
             |> bxor(rotl8.(b, 2))
             |> bxor(rotl8.(b, 3))
             |> bxor(rotl8.(b, 4))
             |> bxor(0x63)
           end
           |> List.to_tuple()
         end).()

  @nb 8
  @nk 8
  @rounds 14
  # ShiftRows offsets for rows 1–3 with an eight-column block.
  @shifts {0, 1, 3, 4}

  @doc "Expands a 32-byte key into its round keys."
  def expand_key(<<key::binary-32>>) do
    words = for <<w::binary-4 <- key>>, do: :binary.bin_to_list(w)

    {words, _} =
      Enum.reduce(@nk..(@nb * (@rounds + 1) - 1), {Enum.reverse(words), 1}, &next_word/2)

    words
    |> Enum.reverse()
    |> Enum.chunk_every(@nb)
    |> Enum.map(&(&1 |> List.flatten() |> List.to_tuple()))
  end

  # Word i of the key schedule, from word i - 1 (the head) and i - Nk.
  defp next_word(i, {[prev | _] = words, rcon}) do
    {temp, rcon} =
      cond do
        rem(i, @nk) == 0 ->
          [a, b, c, d] = prev
          [x | rest] = Enum.map([b, c, d, a], &sbox/1)
          {[bxor(x, rcon) | rest], xtime(rcon)}

        rem(i, @nk) == 4 ->
          {Enum.map(prev, &sbox/1), rcon}

        true ->
          {prev, rcon}
      end

    {[Enum.zip_with(Enum.at(words, @nk - 1), temp, &bxor/2) | words], rcon}
  end

  @doc "Encrypts one 32-byte block with expanded round keys."
  def encrypt(<<block::binary-32>>, [first | rest]) do
    state = block |> :binary.bin_to_list() |> List.to_tuple() |> add(first)
    {middle, [last]} = Enum.split(rest, @rounds - 1)

    state =
      Enum.reduce(middle, state, fn key, state ->
        state |> sub_bytes() |> shift_rows() |> mix_columns() |> add(key)
      end)

    state |> sub_bytes() |> shift_rows() |> add(last) |> Tuple.to_list() |> :binary.list_to_bin()
  end

  defp sbox(byte), do: elem(@sbox, byte)

  defp xtime(a) when (a &&& 0x80) != 0, do: bxor(a <<< 1 &&& 0xFF, 0x1B)
  defp xtime(a), do: a <<< 1

  defp add(state, key) do
    for(i <- 0..(4 * @nb - 1), do: bxor(elem(state, i), elem(key, i))) |> List.to_tuple()
  end

  defp sub_bytes(state), do: state |> Tuple.to_list() |> Enum.map(&sbox/1) |> List.to_tuple()

  # Byte i is row rem(i, 4), column div(i, 4).
  defp shift_rows(state) do
    for col <- 0..(@nb - 1), row <- 0..3 do
      elem(state, rem(col + elem(@shifts, row), @nb) * 4 + row)
    end
    |> List.to_tuple()
  end

  defp mix_columns(state) do
    for col <- 0..(@nb - 1),
        [a, b, c, d] = [
          elem(state, col * 4),
          elem(state, col * 4 + 1),
          elem(state, col * 4 + 2),
          elem(state, col * 4 + 3)
        ],
        byte <- [
          bxor(bxor(xtime(a), bxor(xtime(b), b)), bxor(c, d)),
          bxor(bxor(a, xtime(b)), bxor(bxor(xtime(c), c), d)),
          bxor(bxor(a, b), bxor(xtime(c), bxor(xtime(d), d))),
          bxor(bxor(bxor(xtime(a), a), b), bxor(c, xtime(d)))
        ] do
      byte
    end
    |> List.to_tuple()
  end
end
