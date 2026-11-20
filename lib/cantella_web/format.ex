defmodule CantellaWeb.Format do
  @moduledoc "Human-readable sizes, durations and times for templates."

  @kb 1024
  @mb 1024 * 1024
  @gb 1024 * 1024 * 1024
  @tb 1024 * 1024 * 1024 * 1024

  def size(nil), do: nil
  def size(bytes) when bytes < @kb, do: "#{bytes} B"
  def size(bytes) when bytes < @mb, do: "#{Float.round(bytes / @kb, 1)} KB"
  def size(bytes) when bytes < @gb, do: "#{Float.round(bytes / @mb, 1)} MB"
  def size(bytes) when bytes < @tb, do: "#{Float.round(bytes / @gb, 2)} GB"
  def size(bytes), do: "#{Float.round(bytes / @tb, 2)} TB"

  @doc "A count with thousands separators: 12,486."
  def count(n) do
    n
    |> Integer.to_string()
    |> String.reverse()
    |> String.replace(~r/(\d{3})(?=\d)/, "\\1,")
    |> String.reverse()
  end

  @doc "A long span of listening, to the nearest minute: 3 d 4 h, 9 h 12 min."
  def playing_time(ms) do
    minutes = div(ms + 30_000, 60_000)
    {d, h, m} = {div(minutes, 1440), div(rem(minutes, 1440), 60), rem(minutes, 60)}

    cond do
      d > 0 -> "#{d} d #{h} h"
      h > 0 -> "#{h} h #{m} min"
      true -> "#{m} min"
    end
  end

  def format(:flac), do: "FLAC"
  def format(:mp3), do: "MP3"
  def format(:m4a), do: "M4A"
  def format(:ogg), do: "OGG"
  def format(:opus), do: "OPUS"
  def format(:wav), do: "WAV"
  def format(:aiff), do: "AIFF"
  def format(:wv), do: "WavPack"
  def format(other) when is_atom(other), do: other |> Atom.to_string() |> String.upcase()

  @doc """
  A file type (`Cantella.Library.FileType`) as a label: "FLAC", "ALAC",
  "MP3", or "FLAC 24/96" when a lossless type isn't CD quality.
  """

  alias Cantella.Library.FileType

  def file_type(%FileType{} = type) do
    name = if type.format == :m4a and type.lossless, do: "ALAC", else: format(type.format)

    case type.resolution do
      {depth, rate} when type.lossless ->
        if FileType.cd_quality?(type), do: name, else: "#{name} #{depth}/#{khz(rate)}"

      _ ->
        name
    end
  end

  defp khz(rate) when rem(rate, 1000) == 0, do: "#{div(rate, 1000)}"
  defp khz(rate), do: :erlang.float_to_binary(rate / 1000, decimals: 1)

  def duration(nil), do: nil

  def duration(ms) do
    total = div(ms + 500, 1000)
    {h, m, s} = {div(total, 3600), div(rem(total, 3600), 60), rem(total, 60)}
    pad = &String.pad_leading(Integer.to_string(&1), 2, "0")
    if h > 0, do: "#{h}:#{pad.(m)}:#{pad.(s)}", else: "#{m}:#{pad.(s)}"
  end

  def datetime(nil), do: nil
  def datetime(%DateTime{} = dt), do: Calendar.strftime(dt, "%-d %b %Y, %H:%M UTC")
end
