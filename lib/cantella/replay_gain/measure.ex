defmodule Cantella.ReplayGain.Measure do
  @moduledoc """
  Measures files' loudness with ffmpeg's `ebur128` filter (EBU R128, true
  peak), in one pass: each file on its own, and all of them joined for
  the album. The filter's summary has one decimal place, so each
  measurement's last frame metadata is read instead (`lavfi.r128.I` to
  three places, `lavfi.r128.true_peak` as a ratio).
  """

  @doc """
  Measures `paths` as one album. Returns `{:ok, %{tracks: [%{lufs,
  peak}], album: %{lufs, peak}}}` in the same order, or `{:error,
  message}`.
  """
  def album(ffmpeg, paths) when paths != [] do
    dir =
      Path.join(System.tmp_dir!(), "cantella-replaygain-#{System.unique_integer([:positive])}")

    File.mkdir_p!(dir)

    try do
      run(ffmpeg, paths, dir)
    after
      File.rm_rf(dir)
    end
  end

  defp run(ffmpeg, paths, dir) do
    count = length(paths)
    log = fn name -> Path.join(dir, "#{name}.log") end

    measure = fn name ->
      "ebur128=peak=true:metadata=1:framelog=quiet,ametadata=mode=print:file=#{escape(log.(name))}"
    end

    # Every input split in two: one measured alone, one joined for the album.
    graph =
      Enum.map_join(0..(count - 1), ";", fn i ->
        "[#{i}:a:0]aformat=sample_fmts=fltp,asplit=2[t#{i}][j#{i}];[t#{i}]#{measure.("t#{i}")}[o#{i}]"
      end) <>
        ";" <>
        Enum.map_join(0..(count - 1), "", &"[j#{&1}]") <>
        "concat=n=#{count}:v=0:a=1,#{measure.("album")}[album]"

    inputs = Enum.flat_map(paths, &["-protocol_whitelist", "file,pipe", "-i", &1])

    outputs =
      Enum.flat_map(0..(count - 1), &["-map", "[o#{&1}]", "-f", "null", "-"]) ++
        ["-map", "[album]", "-f", "null", "-"]

    case System.cmd(
           ffmpeg,
           ~w(-nostdin -hide_banner -v error) ++ inputs ++ ["-filter_complex", graph] ++ outputs,
           stderr_to_stdout: true
         ) do
      {_, 0} ->
        with {:ok, tracks} <- collect(Enum.map(0..(count - 1), &log.("t#{&1}"))),
             {:ok, [album]} <- collect([log.("album")]) do
          {:ok, %{tracks: tracks, album: album}}
        end

      {output, _} ->
        {:error,
         output
         |> String.trim()
         |> String.split("\n")
         |> List.last()
         |> Kernel.||("ffmpeg failed")}
    end
  end

  # Filter option values are escaped for the filtergraph.
  defp escape(path), do: String.replace(path, ~r/([\\':,;\[\]])/, "\\\\\\1")

  defp collect(logs) do
    Enum.reduce_while(logs, {:ok, []}, fn path, {:ok, acc} ->
      case last_values(path) do
        {:ok, values} -> {:cont, {:ok, acc ++ [values]}}
        error -> {:halt, error}
      end
    end)
  end

  # The last frame's integrated loudness and true peak: what they came to
  # over the whole input.
  defp last_values(path) do
    with {:ok, text} <- File.read(path) do
      values =
        text
        |> String.split("\n")
        |> Enum.reduce(%{}, fn line, acc ->
          case line do
            "lavfi.r128.I=" <> v -> Map.put(acc, :lufs, number(v))
            "lavfi.r128.true_peak=" <> v -> Map.put(acc, :peak, number(v))
            _ -> acc
          end
        end)

      case values do
        %{lufs: lufs, peak: peak} when is_float(lufs) and is_float(peak) -> {:ok, values}
        _ -> {:error, "Nothing could be measured"}
      end
    else
      _ -> {:error, "Nothing could be measured"}
    end
  end

  defp number(value) do
    case Float.parse(String.trim(value)) do
      {n, _} -> n
      :error -> nil
    end
  end
end
