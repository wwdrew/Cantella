defmodule Cantella.Acquisition.Quality do
  @moduledoc """
  What a result's title says about its audio (#119): its format and, for
  lossless, its bit depth, plus whether it mentions a log or cue. Read
  from words such as "FLAC 24bit", "[MP3 V0]" or "320", as Lidarr's
  quality parser does; the files themselves say for sure once imported.
  """

  @doc """
  `%{format, bits, bitrate, log, cue}`: format is one of :flac, :alac,
  :wav, :mp3, :aac, :opus, :ogg or nil when the title doesn't say.
  """
  def parse(title) do
    t = String.downcase(title)

    lossy? = t =~ ~r/\b(mp3|lame)\b|\bv0\b|\bv2\b|\b320\s*(kbps|k)?\b/

    format =
      cond do
        # "FLAC/320", "FLAC + MP3": it names both, so which it is isn't said.
        lossy? and t =~ ~r/\b(flac|alac|wav|aiff)\b/ -> nil
        t =~ ~r/\bflac\b/ -> :flac
        t =~ ~r/\balac\b/ -> :alac
        t =~ ~r/\b(wav|aiff)\b/ -> :wav
        lossy? -> :mp3
        t =~ ~r/\b(aac|m4a)\b/ -> :aac
        t =~ ~r/\bopus\b/ -> :opus
        t =~ ~r/\b(ogg|vorbis)\b/ -> :ogg
        true -> nil
      end

    %{
      format: format,
      bits:
        cond do
          format not in [:flac, :alac, :wav] -> nil
          t =~ ~r/\b24[\s-]?bits?\b|\b24[\s\/-]?(44|48|88|96|176|192)|\bhi-?res\b/ -> 24
          true -> 16
        end,
      bitrate:
        cond do
          format != :mp3 -> nil
          t =~ ~r/\bv0\b/ -> "V0"
          t =~ ~r/\bv2\b/ -> "V2"
          t =~ ~r/\b320\b/ -> "320"
          t =~ ~r/\b256\b/ -> "256"
          t =~ ~r/\b192\b/ -> "192"
          true -> nil
        end,
      log: t =~ ~r/\blog\b|\b100\s?%/,
      cue: t =~ ~r/\bcue\b/
    }
  end

  @doc "A quality in words, such as \"FLAC 24-bit\" or \"MP3 V0\"; nil when unknown."
  def label(%{format: nil}), do: nil
  def label(%{format: format, bits: 24}), do: "#{name(format)} 24-bit"
  def label(%{format: :mp3, bitrate: rate}) when is_binary(rate), do: "MP3 #{rate}"
  def label(%{format: format}), do: name(format)

  defp name(:flac), do: "FLAC"
  defp name(:alac), do: "ALAC"
  defp name(:wav), do: "WAV"
  defp name(:mp3), do: "MP3"
  defp name(:aac), do: "AAC"
  defp name(:opus), do: "Opus"
  defp name(:ogg), do: "Ogg Vorbis"

  @doc "Higher is better, for sorting results until Download Rules (#121) rank them."
  def rank(%{format: format, bits: bits}) do
    case format do
      :flac when bits == 24 -> 7
      :flac -> 6
      :alac -> 5
      :wav -> 4
      :mp3 -> 3
      f when f in [:aac, :opus, :ogg] -> 2
      nil -> 1
    end
  end
end
