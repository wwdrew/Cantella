defmodule Cantella.ReplayGain.Tags do
  @moduledoc """
  ReplayGain as each format tags it (#97, decision 1), as rsgain writes it:

    * Vorbis comments (FLAC, Ogg Vorbis): `REPLAYGAIN_TRACK_GAIN`
      (`-8.10 dB`), `REPLAYGAIN_TRACK_PEAK` (`0.998962`), the album's,
      and `REPLAYGAIN_REFERENCE_LOUDNESS` (`-18.00 LUFS`).
    * ID3 (MP3, WAV, AIFF): the same names as `TXXX` frames.
    * APEv2 (WavPack): the same names.
    * MP4 (AAC, ALAC): `----:com.apple.iTunes:replaygain_*`, lower case.
    * Opus: `R128_TRACK_GAIN` and `R128_ALBUM_GAIN` (RFC 7845), whole
      numbers in 1/256 dB against −23 LUFS, and no peak.

  Values are read whatever case another tool wrote them in, and written
  in these spellings, the old spellings deleted.

  AAC and ALAC also get Apple's Sound Check, `----:com.apple.iTunes:iTunNORM`
  (#111), derived from the track's ReplayGain as beets and Mp3tag derive
  it, when it's switched on.
  """

  alias Cantella.ReplayGain
  alias Cantella.Tagging.Profile

  @names ~w(track_gain track_peak album_gain album_peak reference_loudness)
  @itunnorm "----:com.apple.iTunes:iTunNORM"

  @doc """
  What a file's tags say, as ReplayGain 2.0 would: `%{track_gain,
  track_peak, album_gain, album_peak, version}` (gains in dB, nil when
  absent), with `version` 1 for ReplayGain 1 (an 89 dB reference).
  """
  def read(%{format: format, tags: tags}) do
    tags = Map.new(tags || %{}, fn {k, v} -> {String.downcase(k), List.first(List.wrap(v))} end)

    if format == :opus and (tags["r128_track_gain"] || tags["r128_album_gain"]) do
      %{
        track_gain: r128(tags["r128_track_gain"]),
        album_gain: r128(tags["r128_album_gain"]),
        track_peak: nil,
        album_peak: nil,
        version: 2
      }
    else
      value = fn name -> Enum.find_value(keys(format, name), &tags[String.downcase(&1)]) end
      reference = value.("reference_loudness")

      %{
        track_gain: number(value.("track_gain")),
        track_peak: number(value.("track_peak")),
        album_gain: number(value.("album_gain")),
        album_peak: number(value.("album_peak")),
        version: if(reference && String.contains?(reference, "89"), do: 1, else: 2),
        soundcheck: if(format == :m4a, do: soundcheck_gain(tags[String.downcase(@itunnorm)]))
      }
    end
  end

  @doc """
  Sound Check for a ReplayGain gain (dB) and peak (a ratio of full scale),
  as beets' mediafile encodes it: ten hex fields, the gain in Apple's
  1/1000 and 1/2500 scales for each channel, the peak as a sample value,
  and four fields no one knows the use of, as zero.
  """
  def soundcheck(gain, peak) do
    scale = fn base -> max(min(round(:math.pow(10, gain / -10) * base), 65_534), 1) end
    g1 = scale.(1000)
    g2 = scale.(2500)
    p = trunc((peak || 0.0) * 32_768)

    [g1, g1, g2, g2, 0, 0, p, p, 0, 0]
    |> Enum.map_join(fn n -> " " <> String.pad_leading(Integer.to_string(n, 16), 8, "0") end)
  end

  @doc "The ReplayGain gain a Sound Check value stands for, or nil."
  def soundcheck_gain(nil), do: nil

  def soundcheck_gain(value) do
    case value |> String.split() |> Enum.take(2) |> Enum.map(&Integer.parse(&1, 16)) do
      [{a, ""}, {b, ""}] when max(a, b) > 0 -> -10 * :math.log10(max(a, b) / 1000)
      _ -> nil
    end
  end

  # Every spelling a tool might have used, the standard one first.
  # APEv2 keys match whatever their case, so one spelling covers them.
  defp keys(format, name) do
    upper = "REPLAYGAIN_" <> String.upcase(name)
    lower = "replaygain_" <> name

    case Profile.tag_format(format) do
      "vorbis" -> [upper]
      "id3" -> ["TXXX:" <> upper, "TXXX:" <> lower]
      "mp4" -> ["----:com.apple.iTunes:" <> lower, "----:com.apple.iTunes:" <> upper]
      "ape" -> [upper]
    end
  end

  # An Opus gain is against −23 LUFS; ReplayGain 2.0's is against −18.
  defp r128(nil), do: nil

  defp r128(value) do
    case Integer.parse(String.trim(value)) do
      {q78, _} -> q78 / 256 + (ReplayGain.reference() - -23.0)
      :error -> nil
    end
  end

  defp number(nil), do: nil

  defp number(value) do
    case Float.parse(String.trim(value)) do
      {n, _} -> n
      :error -> nil
    end
  end

  @doc """
  The tags to write for one file, from its measurement and its set's
  album: `%{set: %{key => [value]}, delete: [keys]}`, deleting other
  spellings the file has.
  """
  def write(%{format: format, tags: tags}, track, album, opts \\ []) do
    present = Map.keys(tags || %{})

    if format == :opus do
      wanted = %{
        "R128_TRACK_GAIN" => [q78(track["lufs"])],
        "R128_ALBUM_GAIN" => [q78(album.lufs)]
      }

      # ReplayGain names have no place in an Opus file.
      stale =
        Enum.filter(present, fn key ->
          k = String.downcase(key)

          String.starts_with?(k, "replaygain_") or
            (k in ~w(r128_track_gain r128_album_gain) and not Map.has_key?(wanted, key))
        end)

      %{set: wanted, delete: stale}
    else
      values = %{
        "track_gain" => db(ReplayGain.gain(track["lufs"])),
        "track_peak" => peak(track["peak"]),
        "album_gain" => db(ReplayGain.gain(album.lufs)),
        "album_peak" => peak(album.peak),
        "reference_loudness" =>
          :erlang.float_to_binary(ReplayGain.reference(), decimals: 2) <> " LUFS"
      }

      set = Map.new(@names, &{hd(keys(format, &1)), [values[&1]]})

      set =
        if format == :m4a and opts[:soundcheck],
          do:
            Map.put(set, @itunnorm, [soundcheck(ReplayGain.gain(track["lufs"]), track["peak"])]),
          else: set

      spellings =
        for(name <- @names, key <- keys(format, name), do: String.downcase(key)) ++
          if(format == :m4a and opts[:soundcheck], do: [String.downcase(@itunnorm)], else: [])

      stale =
        Enum.filter(present, &(String.downcase(&1) in spellings and not Map.has_key?(set, &1)))

      %{set: set, delete: stale}
    end
  end

  defp db(gain), do: :erlang.float_to_binary(gain * 1.0, decimals: 2) <> " dB"
  defp peak(peak), do: :erlang.float_to_binary(peak * 1.0, decimals: 6)

  defp q78(lufs), do: Integer.to_string(round((-23.0 - lufs) * 256))
end
