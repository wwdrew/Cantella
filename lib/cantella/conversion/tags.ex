defmodule Cantella.Conversion.Tags do
  @moduledoc """
  The tags a converted Copy carries, from its original's (#37). Between
  Vorbis comments (FLAC to FLAC or Opus) every tag is copied as it is.
  Across formats, the editable fields go through the tag writer's own
  `Profile`, and the other common tags through the table below, named as
  MusicBrainz Picard names them; anything else is named in the preview as
  not carried. ReplayGain is carried only from lossless to lossless: a
  lossy encode changes the levels.
  """

  alias Cantella.Tagging
  alias Cantella.Tagging.Profile

  # Common tags beyond the editable fields: Vorbis, ID3v2.4, MP4.
  # release_type / release_status live in Profile now.
  @extras %{
    script: ["SCRIPT", "TXXX:SCRIPT", "----:com.apple.iTunes:SCRIPT"],
    asin: ["ASIN", "TXXX:ASIN", "----:com.apple.iTunes:ASIN"]
  }

  @replaygain %{
    replaygain_track_gain: [
      "REPLAYGAIN_TRACK_GAIN",
      "TXXX:REPLAYGAIN_TRACK_GAIN",
      "----:com.apple.iTunes:replaygain_track_gain"
    ],
    replaygain_track_peak: [
      "REPLAYGAIN_TRACK_PEAK",
      "TXXX:REPLAYGAIN_TRACK_PEAK",
      "----:com.apple.iTunes:replaygain_track_peak"
    ],
    replaygain_album_gain: [
      "REPLAYGAIN_ALBUM_GAIN",
      "TXXX:REPLAYGAIN_ALBUM_GAIN",
      "----:com.apple.iTunes:replaygain_album_gain"
    ],
    replaygain_album_peak: [
      "REPLAYGAIN_ALBUM_PEAK",
      "TXXX:REPLAYGAIN_ALBUM_PEAK",
      "----:com.apple.iTunes:replaygain_album_peak"
    ]
  }

  # Written by encoders and players, about the file rather than the music.
  @ignored ~w(encoder encodedby encoded_by tsse tenc ©too itunsmpb itunnorm
              ----:com.apple.itunes:itunsmpb ----:com.apple.itunes:itunnorm
              waveformatextensible_channel_mask)

  @doc """
  What to send the tag writer for a Copy in `target_format` (`"vorbis"`,
  `"id3"` or `"mp4"`): `%{set, delete}`. `lossless` says whether both
  the original and the Copy are lossless.
  """
  def for_copy(original, target_format, lossless) do
    tags = original.tags || %{}
    source_format = Profile.tag_format(original.format)

    if source_format == "vorbis" and target_format == "vorbis" do
      set =
        tags
        |> Enum.reject(fn {key, _} -> String.downcase(key) in @ignored end)
        |> Enum.reject(fn {key, _} -> not lossless and replaygain?(key) end)
        |> Map.new()

      %{set: set, delete: []}
    else
      %{set: set} = Profile.instructions(target_format, Tagging.tag_values(original))

      extras =
        for {_field, keys} <- extra_table(lossless),
            values = find(tags, keys),
            values != [],
            into: %{},
            do: {written_key(keys, target_format), values}

      # Freeform MP4 atoms carry over between M4As as they are.
      freeform =
        if source_format == "mp4" and target_format == "mp4" do
          for {key, values} <- tags,
              String.starts_with?(key, "----:"),
              not covered?(key),
              lossless or not replaygain?(key),
              into: %{},
              do: {key, values}
        else
          %{}
        end

      %{set: freeform |> Map.merge(extras) |> Map.merge(set), delete: []}
    end
  end

  @doc """
  The original's tags a Copy in `target_format` won't carry, as the
  original names them.
  """
  def not_carried(original, target_format, lossless) do
    tags = original.tags || %{}
    source_format = Profile.tag_format(original.format)

    cond do
      source_format == "vorbis" and target_format == "vorbis" ->
        if lossless, do: [], else: tags |> Map.keys() |> Enum.filter(&replaygain?/1)

      true ->
        tags
        |> Map.keys()
        |> Enum.reject(&(String.downcase(&1) in @ignored))
        |> Enum.reject(
          &(covered?(&1) or
              (source_format == "mp4" and target_format == "mp4" and
                 String.starts_with?(&1, "----:")))
        )
        |> Kernel.++(if lossless, do: [], else: tags |> Map.keys() |> Enum.filter(&replaygain?/1))
        |> Kernel.++(unreadable(original, source_format))
        |> Enum.uniq()
    end
  end

  @doc """
  What to send the tag writer to bring a Copy's tags (`copy_tags`) into
  line with its original's: only the keys that differ, and the carried
  keys the original no longer has. Tags the Copy alone holds that a Copy
  never carries (such as ReplayGain measured on it) stay.
  """
  def update(original, copy_tags, target_format, lossless) do
    %{set: wanted} = for_copy(original, target_format, lossless)
    copy_tags = copy_tags || %{}

    current =
      Map.new(copy_tags, fn {k, v} -> {String.downcase(k), shown(target_format, k, v)} end)

    wanted_keys = MapSet.new(Map.keys(wanted), &String.downcase/1)
    verbatim = Profile.tag_format(original.format) == "vorbis" and target_format == "vorbis"

    set =
      for {key, values} <- wanted,
          current[String.downcase(key)] != shown(target_format, key, values),
          into: %{},
          do: {key, values}

    delete =
      for key <- Map.keys(copy_tags),
          lower = String.downcase(key),
          not MapSet.member?(wanted_keys, lower),
          lower not in @ignored,
          lossless or not replaygain?(key),
          verbatim or covered?(key) or
            (target_format == "mp4" and String.starts_with?(key, "----:") and
               Profile.tag_format(original.format) == "mp4"),
          do: key

    %{set: set, delete: delete}
  end

  # Values as the tag reader gives them back, to compare: MP4 numbers
  # read as "n/total" (no total when 0), flags as "1".
  defp shown("mp4", key, values) when key in ["trkn", "disk"] do
    case Enum.map(List.wrap(values), &to_string/1) do
      [n, "0"] -> [n]
      [n, total] -> ["#{n}/#{total}"]
      other -> other
    end
  end

  defp shown(_format, _key, values), do: values |> List.wrap() |> Enum.map(&to_string/1)

  # Tags the original has for an editable field whose value the tag
  # writer can't read (an ISRC too short, an MBID that isn't one): the
  # Profile leaves them out, so the preview must say so.
  defp unreadable(_original, nil), do: []

  defp unreadable(original, source_format) do
    tags = original.tags || %{}
    values = Tagging.tag_values(original)

    for field <- Profile.fields(),
        values[field] in [nil, {nil, nil}],
        wanted = MapSet.new(Profile.keys(source_format, field), &String.downcase/1),
        {key, value} <- tags,
        MapSet.member?(wanted, String.downcase(key)),
        Enum.any?(List.wrap(value), &(String.trim(to_string(&1)) != "")),
        do: key
  end

  defp extra_table(true), do: Map.merge(@extras, @replaygain)
  defp extra_table(false), do: @extras

  defp written_key([vorbis, _id3, _mp4], "vorbis"), do: vorbis
  defp written_key([_vorbis, id3, _mp4], "id3"), do: id3
  defp written_key([_vorbis, _id3, mp4], "mp4"), do: mp4

  defp find(tags, keys) do
    wanted = MapSet.new(keys, &String.downcase/1)

    Enum.find_value(tags, [], fn {key, values} ->
      if MapSet.member?(wanted, String.downcase(key)), do: List.wrap(values)
    end)
  end

  # Opus's R128 gains are ReplayGain too.
  defp replaygain?(key), do: String.downcase(key) =~ ~r/(^|:)(replaygain_|r128_)/

  # A key the Profile or the table above reads, in any format.
  defp covered?(key) do
    lower = String.downcase(key)

    profile =
      for format <- ["vorbis", "id3", "mp4", "ape"],
          field <- Profile.fields(),
          k <- Profile.keys(format, field),
          do: String.downcase(k)

    table = for {_f, keys} <- Map.merge(@extras, @replaygain), k <- keys, do: String.downcase(k)

    # ID3's TXXX keys may carry their description in any case, and Vorbis
    # track/disc totals ride with their numbers.
    lower in profile or lower in table or replaygain?(lower)
  end
end
