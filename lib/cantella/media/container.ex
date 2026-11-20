defmodule Cantella.Media.Container do
  @moduledoc """
  Splits an audio file into its Audio Payload and everything else, the
  skeleton (ADR-0001).

  | Container | Audio Payload | Skeleton |
  |---|---|---|
  | FLAC | frames after the last metadata block | `fLaC` and metadata blocks, plus any leading ID3v2 or trailing tags |
  | MP3 | everything between leading and trailing tags | ID3v2, ID3v1, Lyrics3v2 and APEv2 tags |
  | MP4 | the payload of each `mdat` atom | every other atom, and `mdat` headers |
  | Ogg (Vorbis, Opus) | the body of each page after the header packets | the header packets' pages, and every page header |
  | WAV | the `data` chunk body | RIFF header and every other chunk (including ID3) |
  | AIFF | the `SSND` sound data after its 8-byte header | FORM header and every other chunk |
  | WavPack | everything before trailing tags | trailing ID3v1 / APEv2 |

  Ogg page headers count as skeleton because they carry a sequence number and
  checksum that change when a tag edit adds or removes header pages; the page
  bodies holding audio never change.

  Reads only headers, so large files cost a few small reads. Never writes.
  """

  import Bitwise

  @type segment :: {:meta | :audio, offset :: non_neg_integer(), length :: pos_integer()}
  @type t :: %{
          container: :flac | :mp3 | :mp4 | :ogg | :wav | :aiff | :wv,
          size: non_neg_integer(),
          segments: [segment]
        }

  @doc """
  Splits the file at `path` into segments covering the whole file, in order.
  `format` (from the file name) is only used when the content doesn't say:
  MP3 has no signature of its own.
  """
  @spec split(String.t(), atom()) :: {:ok, t} | {:error, String.t()}
  def split(path, format) do
    case :file.open(path, [:read, :raw, :binary]) do
      {:ok, io} ->
        try do
          {:ok, size} = :file.position(io, :eof)
          {container, segments} = split(io, size, format)

          if Enum.any?(segments, &match?({:audio, _, _}, &1)),
            do: {:ok, %{container: container, size: size, segments: segments}},
            else: {:error, "No audio data found"}
        catch
          {:malformed, message} -> {:error, message}
        after
          :file.close(io)
        end

      {:error, reason} ->
        {:error, "Can't be opened (#{reason})"}
    end
  end

  @doc "Total length of the segments of one kind."
  def length_of(segments, kind) do
    for {^kind, _off, len} <- segments, reduce: 0, do: (acc -> acc + len)
  end

  defp split(io, size, format) do
    start = leading_id3(io, 0, size)

    cond do
      read(io, start, 4) == "fLaC" ->
        {:flac, flac(io, start, size)}

      start == 0 and match?(<<_::32, "ftyp">>, read(io, 0, 8)) ->
        {:mp4, mp4(io, size)}

      start == 0 and read(io, 0, 4) == "OggS" ->
        {:ogg, ogg(io, size)}

      start == 0 and wav_header?(read(io, 0, 12)) ->
        {:wav, wav(io, size)}

      start == 0 and aiff_header?(read(io, 0, 12)) ->
        {:aiff, aiff(io, size)}

      start == 0 and read(io, 0, 4) == "wvpk" ->
        {:wv, wavpack(io, size)}

      format == :mp3 ->
        {:mp3, mp3(io, start, size)}

      true ->
        malformed("Not a FLAC, MP3, MP4, Ogg, WAV, AIFF or WavPack file")
    end
  end

  ## MP3

  defp mp3(io, start, size) do
    stop = trailing(io, start, size)
    segments([{:meta, 0, start}, {:audio, start, stop - start}, {:meta, stop, size - stop}])
  end

  ## FLAC

  defp flac(io, start, size) do
    audio_start = flac_blocks(io, start + 4, size)
    stop = trailing(io, audio_start, size)

    segments([
      {:meta, 0, audio_start},
      {:audio, audio_start, stop - audio_start},
      {:meta, stop, size - stop}
    ])
  end

  defp flac_blocks(io, off, size) do
    case read(io, off, 4) do
      <<last::1, type::7, len::24>> when type != 127 and off + 4 + len <= size ->
        if last == 1, do: off + 4 + len, else: flac_blocks(io, off + 4 + len, size)

      _ ->
        malformed("FLAC metadata is damaged")
    end
  end

  ## MP4

  defp mp4(io, size) do
    io
    |> atoms(0, size, [])
    |> Enum.flat_map(fn
      {"mdat", off, len, header} -> [{:meta, off, header}, {:audio, off + header, len - header}]
      {_type, off, len, _header} -> [{:meta, off, len}]
    end)
    |> segments()
  end

  defp atoms(_io, off, size, acc) when off >= size, do: Enum.reverse(acc)

  defp atoms(io, off, size, acc) do
    {len, header, type} =
      case read(io, off, 16) do
        <<1::32, type::binary-4, large::64, _::binary>> -> {large, 16, type}
        <<0::32, type::binary-4, _::binary>> -> {size - off, 8, type}
        <<len::32, type::binary-4, _::binary>> -> {len, 8, type}
        _ -> malformed("MP4 atoms are damaged")
      end

    if len < header or off + len > size, do: malformed("MP4 atoms are damaged")
    atoms(io, off + len, size, [{type, off, len, header} | acc])
  end

  ## Ogg

  defp ogg(io, size), do: io |> ogg_pages(0, size, nil, []) |> segments()

  # `state` is nil before the first page, then {serial, header packets still
  # to come}. Vorbis has three header packets (identification, comments,
  # setup) and Opus two (head, tags); each ends its page, so audio packets
  # start on a page of their own.
  defp ogg_pages(_io, off, size, _state, acc) when off == size, do: Enum.reverse(acc)

  defp ogg_pages(io, off, size, state, acc) do
    {serial, header, body} =
      case read(io, off, 27 + 255) do
        <<"OggS", 0, _type, _granule::64, serial::little-32, _seq::32, _crc::32, count,
          lacing::binary-size(count), _::binary>> ->
          {serial, 27 + count, lacing}

        _ ->
          malformed("Ogg pages are damaged")
      end

    body_len = for <<n <- body>>, reduce: 0, do: (sum -> sum + n)
    if off + header + body_len > size, do: malformed("Ogg pages are damaged")
    packets_ended = for <<n <- body>>, n < 255, reduce: 0, do: (sum -> sum + 1)

    case state || {serial, ogg_header_packets(read(io, off + header, 8))} do
      {^serial, left} when left > 0 ->
        page = {:meta, off, header + body_len}
        state = {serial, max(left - packets_ended, 0)}
        ogg_pages(io, off + header + body_len, size, state, [page | acc])

      {^serial, 0} = state ->
        pages = [{:audio, off + header, body_len}, {:meta, off, header}]
        ogg_pages(io, off + header + body_len, size, state, pages ++ acc)

      _ ->
        malformed("Ogg files with more than one stream aren't supported")
    end
  end

  defp ogg_header_packets(<<1, "vorbis", _>>), do: 3
  defp ogg_header_packets("OpusHead"), do: 2
  defp ogg_header_packets(_), do: malformed("Only Ogg Vorbis and Opus are supported")

  ## WAV

  # The audio is the `data` chunk body. Streaming WAVs (unknown size) are
  # refused so they don't get a wrong hash.
  defp wav(io, size) do
    case riff_chunks(io, 12, size, :little) do
      {"data", data_off, data_len, _} ->
        segments([
          {:meta, 0, data_off},
          {:audio, data_off, data_len},
          {:meta, data_off + data_len, size - data_off - data_len}
        ])

      _ ->
        malformed("WAV has no data chunk")
    end
  end

  ## AIFF

  # The audio is the SSND sound data after its 8-byte offset/blocksize
  # header. Odd-sized chunks are padded, as in WAV.
  defp aiff(io, size) do
    case riff_chunks(io, 12, size, :big) do
      {"SSND", chunk_off, chunk_len, _} when chunk_len >= 8 ->
        audio_off = chunk_off + 8
        audio_len = chunk_len - 8

        segments([
          {:meta, 0, audio_off},
          {:audio, audio_off, audio_len},
          {:meta, audio_off + audio_len, size - audio_off - audio_len}
        ])

      {"SSND", _, _, _} ->
        malformed("AIFF SSND chunk is damaged")

      _ ->
        malformed("AIFF has no SSND chunk")
    end
  end

  # Walks RIFF/FORM chunks until `data` (WAV) or `SSND` (AIFF). `endian`
  # is the chunk-size byte order. Returns `{id, data_off, data_len, next}`.
  defp riff_chunks(io, off, size, endian) when off + 8 <= size do
    <<id::binary-4, size_bin::binary-4>> = read(io, off, 8)

    len =
      case {endian, size_bin} do
        {:little, <<n::little-32>>} -> n
        {:big, <<n::big-32>>} -> n
      end

    # Unknown / streaming size — refuse rather than mis-hash.
    if len == 0xFFFFFFFF, do: malformed("Streaming WAV/AIFF isn't supported")
    data_off = off + 8
    if data_off + len > size, do: malformed("#{id} chunk runs past the end of the file")
    # Chunks are word-aligned; an odd size has a pad byte.
    next = data_off + len + rem(len, 2)

    case id do
      id when id in ["data", "SSND"] -> {id, data_off, len, next}
      _ -> riff_chunks(io, next, size, endian)
    end
  end

  defp riff_chunks(_io, _off, _size, _endian), do: nil

  ## WavPack

  defp wavpack(io, size) do
    stop = trailing(io, 0, size)
    segments([{:audio, 0, stop}, {:meta, stop, size - stop}])
  end

  ## Tags around the audio

  # Some files carry more than one leading ID3v2 tag. Returns where they end.
  defp leading_id3(io, off, size) do
    case read(io, off, 10) do
      <<"ID3", major, _rev, flags, s1, s2, s3, s4>> when bor(bor(s1, s2), bor(s3, s4)) < 0x80 ->
        footer = if major == 4 and band(flags, 0x10) != 0, do: 10, else: 0
        len = 10 + (s1 <<< 21 ||| s2 <<< 14 ||| s3 <<< 7 ||| s4) + footer
        if off + len > size, do: malformed("ID3v2 tag runs past the end of the file")
        leading_id3(io, off + len, size)

      <<"ID3", _::binary>> ->
        malformed("ID3v2 tag header is damaged")

      _ ->
        off
    end
  end

  # Peels ID3v1, Lyrics3v2 and APEv2 tags off the end, in any order.
  # Returns where the audio stops.
  defp trailing(io, start, stop) do
    cond do
      stop - start >= 128 and read(io, stop - 128, 3) == "TAG" ->
        trailing(io, start, stop - 128)

      stop - start >= 15 and read(io, stop - 9, 9) == "LYRICS200" ->
        len =
          case Integer.parse(read(io, stop - 15, 6)) do
            {n, ""} -> n + 15
            _ -> malformed("Lyrics3 tag is damaged")
          end

        trailing(io, start, checked(stop - len, start, "Lyrics3"))

      stop - start >= 32 and read(io, stop - 32, 8) == "APETAGEX" ->
        <<_preamble::binary-8, _version::little-32, len::little-32, _items::little-32,
          flags::little-32, _reserved::binary>> = read(io, stop - 32, 32)

        header = if band(flags, 0x80000000) != 0, do: 32, else: 0
        trailing(io, start, checked(stop - len - header, start, "APEv2"))

      true ->
        stop
    end
  end

  defp checked(off, start, _tag) when off >= start, do: off
  defp checked(_off, _start, tag), do: malformed("#{tag} tag is damaged")

  ## Helpers

  defp wav_header?(<<"RIFF", _::32, "WAVE">>), do: true
  defp wav_header?(_), do: false

  defp aiff_header?(<<"FORM", _::32, form::binary-4>>) when form in ["AIFF", "AIFC"], do: true
  defp aiff_header?(_), do: false

  defp read(io, off, len) do
    case :file.pread(io, off, len) do
      {:ok, data} -> data
      :eof -> ""
      {:error, reason} -> malformed("Can't be read (#{reason})")
    end
  end

  defp malformed(message), do: throw({:malformed, message})

  # Drops empty segments and merges neighbours of the same kind.
  defp segments(list) do
    list
    |> Enum.reject(fn {_kind, _off, len} -> len == 0 end)
    |> Enum.reduce([], fn
      {kind, _off, len}, [{kind, prev_off, prev_len} | rest] ->
        [{kind, prev_off, prev_len + len} | rest]

      segment, acc ->
        [segment | acc]
    end)
    |> Enum.reverse()
  end
end
