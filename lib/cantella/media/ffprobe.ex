defmodule Cantella.Media.FFprobe do
  @moduledoc "Technical info about an audio file's first audio stream, from ffprobe."

  @type info :: %{
          container: String.t() | nil,
          codec: String.t() | nil,
          bitrate: pos_integer() | nil,
          sample_rate: pos_integer() | nil,
          bit_depth: pos_integer() | nil,
          channels: pos_integer() | nil,
          duration_ms: non_neg_integer() | nil
        }

  @spec probe(String.t()) :: {:ok, info} | {:error, String.t()}
  def probe(path) do
    args =
      ~w(-v error -protocol_whitelist file,pipe -print_format json -show_format -show_streams -select_streams a:0) ++
        [path]

    case System.find_executable("ffprobe") do
      nil -> {:error, "ffprobe not found"}
      ffprobe -> ffprobe |> System.cmd(args, stderr_to_stdout: true) |> parse()
    end
  end

  @doc """
  A file's exact length in samples, from its first audio stream's
  duration in its own time base, or nil when that isn't exact (it's
  exact for FLAC and ALAC, whose time base is one sample).
  """
  @spec samples(String.t()) :: non_neg_integer() | nil
  def samples(path) do
    args =
      ~w(-v error -protocol_whitelist file,pipe -print_format json -select_streams a:0 -show_entries stream=duration_ts,time_base,sample_rate) ++
        [path]

    with ffprobe when is_binary(ffprobe) <- System.find_executable("ffprobe"),
         {output, 0} <- System.cmd(ffprobe, args, stderr_to_stdout: true),
         {:ok, %{"streams" => [stream | _]}} <- Jason.decode(output),
         rate when is_integer(rate) <- positive(stream["sample_rate"]),
         true <- stream["time_base"] == "1/#{rate}",
         samples when is_integer(samples) <- stream["duration_ts"] do
      samples
    else
      _ -> nil
    end
  end

  defp parse({output, 0}) do
    case Jason.decode(output) do
      # ffprobe trusts the extension, so a non-audio "x.flac" can come back
      # as a FLAC stream with a sample rate of zero.
      {:ok, %{"streams" => [stream | _], "format" => format}} when is_map(stream) ->
        if positive(stream["sample_rate"]),
          do: {:ok, info(stream, format)},
          else: {:error, "No readable audio stream"}

      {:ok, _} ->
        {:error, "No readable audio stream"}

      {:error, _} ->
        {:error, "ffprobe gave unreadable output"}
    end
  end

  defp parse({output, _status}) do
    {:error,
     output
     |> String.trim()
     |> String.split("\n")
     |> List.last()
     |> then(&(&1 || "ffprobe failed"))}
  end

  defp info(stream, format) do
    %{
      container: format["format_name"],
      codec: stream["codec_name"],
      bitrate: positive(stream["bit_rate"]) || positive(format["bit_rate"]),
      sample_rate: positive(stream["sample_rate"]),
      bit_depth: positive(stream["bits_per_raw_sample"]) || positive(stream["bits_per_sample"]),
      channels: positive(stream["channels"]),
      duration_ms: duration_ms(format["duration"] || stream["duration"])
    }
  end

  defp positive(value) when is_integer(value) and value > 0, do: value

  defp positive(value) when is_binary(value) do
    case Integer.parse(value) do
      {n, _} when n > 0 -> n
      _ -> nil
    end
  end

  defp positive(_), do: nil

  defp duration_ms(value) when is_binary(value) do
    case Float.parse(value) do
      {seconds, _} -> round(seconds * 1000)
      :error -> nil
    end
  end

  defp duration_ms(_), do: nil
end
