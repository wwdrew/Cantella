defmodule Cantella.Acquisition.Spectrum do
  @moduledoc """
  Fake lossless (#123, decision 11): a lossless file made from lossy
  audio still has the lossy encoder's cut-off, a cliff where the sound
  stops. One ffmpeg pass over its first 90 seconds measures three bands:
  12–15.5 kHz, 16.5–19 kHz and 19.8–21 kHz. Real recordings fall away
  gradually: across 110 of the user's own FLACs, 16 dB at most from the
  first band to the second, and 23 at most (a fan remaster) from the
  second to the third. An MP3 at 128 kbps drops 35. A cliff is a drop of
  25 dB or more from one band to the next.

  MP3s at 320 kbps or V0 keep almost everything a CD has and can't be
  told this way, by Cantella or anyone; this catches the common, worse
  kind.
  """

  # dB from one band to the next that counts as a cliff.
  @cliff_16k 25
  @cliff_20k 25
  # A band this quiet has nothing in it to compare.
  @silent -75

  @bands [{12_000, 15_500}, {16_500, 19_000}, {19_800, 21_000}]

  @doc """
  Why a lossless file looks made from lossy audio, or nil when it
  doesn't (or can't be told: too quiet, too low a sample rate).
  """
  def problem(ffmpeg, path) do
    case levels(ffmpeg, path) do
      [low, mid, high] when low > @silent ->
        cond do
          low - mid >= @cliff_16k -> "stops at about 16 kHz, as low-bitrate MP3s do"
          mid - high >= @cliff_20k -> "stops below 20 kHz, as MP3s at 128 kbps or so do"
          true -> nil
        end

      _ ->
        nil
    end
  end

  @doc false
  # Each band's mean level in dB, or nil when ffmpeg couldn't measure.
  def levels(ffmpeg, path) do
    branches = Enum.map_join(0..2, "", &"[b#{&1}]")

    graph =
      "[0:a:0]asplit=3#{branches};" <>
        (@bands
         |> Enum.with_index()
         |> Enum.map_join(";", fn {{from, to}, i} ->
           pass = "highpass=f=#{from}:poles=2,highpass=f=#{from}:poles=2"
           stop = "lowpass=f=#{to}:poles=2,lowpass=f=#{to}:poles=2"
           "[b#{i}]#{pass},#{stop},volumedetect[o#{i}]"
         end))

    outputs = Enum.flat_map(0..2, &["-map", "[o#{&1}]", "-f", "null", "-"])

    case System.cmd(
           ffmpeg,
           ~w(-nostdin -hide_banner -nostats -t 90 -protocol_whitelist file,pipe -i) ++
             [path, "-filter_complex", graph] ++ outputs,
           stderr_to_stdout: true
         ) do
      {output, 0} ->
        values =
          ~r/\[Parsed_volumedetect_(\d+)[^\]]*\] mean_volume: (-?[\d.]+|-inf) dB/
          |> Regex.scan(output)
          |> Enum.map(fn [_, index, value] -> {String.to_integer(index), number(value)} end)
          |> Enum.sort()
          |> Enum.map(&elem(&1, 1))

        if length(values) == 3, do: values

      _ ->
        nil
    end
  end

  defp number("-inf"), do: -200.0

  defp number(text) do
    {value, _} = Float.parse(text)
    value
  end
end
