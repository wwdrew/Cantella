defmodule Cantella.Library.FileType do
  @moduledoc """
  The kind of file an Audio File is: its format, whether it's lossless, and
  for lossless files its resolution (bit depth and sample rate). Two files
  of one Track with the same type are a Duplicate; with different types,
  Copies (see GLOSSARY.md).

  Types order best first: lossless before lossy; lossless by resolution;
  lossy by average bitrate.
  """

  defstruct [:format, :lossless, :resolution]

  @type t :: %__MODULE__{
          format: atom(),
          lossless: boolean(),
          resolution: {pos_integer(), pos_integer()} | nil
        }

  @cd_quality {16, 44_100}
  @format_order [:flac, :wav, :aiff, :wv, :m4a, :ogg, :opus, :mp3]

  @doc "The type of an Audio File, from its format and technical details."
  def of(%{format: format, codec: codec, bit_depth: depth, sample_rate: rate}) do
    lossless = lossless?(format, codec)

    resolution =
      if lossless and is_integer(depth) and is_integer(rate), do: {depth, rate}

    %__MODULE__{format: format, lossless: lossless, resolution: resolution}
  end

  @doc """
  FLAC, WavPack, PCM in WAV/AIFF, and ALAC inside an M4A are lossless.
  """
  def lossless?(:flac, _codec), do: true
  def lossless?(:wv, _codec), do: true
  def lossless?(:wav, codec) when is_binary(codec), do: String.starts_with?(codec, "pcm_")
  def lossless?(:aiff, codec) when is_binary(codec), do: String.starts_with?(codec, "pcm_")
  def lossless?(:m4a, "alac"), do: true
  def lossless?(_format, _codec), do: false

  @doc "Whether a lossless type is at CD quality (16-bit, 44.1 kHz), or unknown."
  def cd_quality?(%__MODULE__{resolution: resolution}),
    do: resolution in [nil, @cd_quality]

  @doc """
  Sorts `{type, average_bitrate}` pairs best first, returning the types.
  The bitrate only orders lossy types; it may be nil.
  """
  def sort(pairs) do
    pairs
    |> Enum.sort_by(fn {type, bitrate} -> rank(type, bitrate) end)
    |> Enum.map(&elem(&1, 0))
  end

  @doc "Audio Files, present ones best first, then missing ones."
  def best_first(files) do
    order =
      files
      |> Enum.map(&{of(&1), &1.bitrate})
      |> sort()
      |> Enum.with_index()
      |> Map.new()

    Enum.sort_by(files, &{&1.missing_since != nil, order[of(&1)]})
  end

  defp rank(%__MODULE__{lossless: true, resolution: res} = type, _bitrate) do
    {depth, rate} = res || {0, 0}
    {0, -depth, -rate, format_index(type)}
  end

  defp rank(%__MODULE__{} = type, bitrate), do: {1, -(bitrate || 0), 0, format_index(type)}

  defp format_index(%__MODULE__{format: format}),
    do: Enum.find_index(@format_order, &(&1 == format)) || length(@format_order)
end
