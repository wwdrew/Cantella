defmodule Cantella.RipLogs.DBpoweramp do
  @moduledoc """
  Reads a dBpoweramp CD Ripper log session. It prints no table of
  contents, but each track's line gives the sectors ripped, "LBA from to
  to", up to but not including `to`. Its CRC32 is of the whole track.
  """

  alias Cantella.RipLogs.Parser

  @header ~r/^dBpoweramp Release (\S+) Digital Audio Extraction Log from (.+)$/m

  @track ~r/^Track (\d+):\s+Ripped LBA (\d+) to (\d+) .*?Filename: (.+)$/

  # A track's own line on how it went, when it didn't go well.
  @problem ~r/^(Insecure|Secure \(Warning|Error)/i

  @doc "Whether a text is a dBpoweramp log."
  def log?(text), do: String.starts_with?(text, "dBpoweramp Release ")

  @doc "A log's sessions: later rips are appended, each under its own header."
  def sessions(text) do
    text
    |> String.replace("\r\n", "\n")
    |> String.split(~r/^(?=dBpoweramp Release )/m, trim: true)
    |> Enum.map(&parse/1)
    |> Enum.reject(&(&1["tracks"] == []))
  end

  defp parse(text) do
    {version, ripped_at} =
      case Regex.run(@header, text) do
        [_, version, ripped_at] -> {version, String.trim(ripped_at)}
        nil -> {nil, nil}
      end

    tracks = text |> String.split("\n") |> blocks()

    %{
      "ripper" => "dBpoweramp",
      "version" => version,
      "language" => "en",
      "ripped_at" => ripped_at,
      "drive" => drive(text),
      "read_offset" => Parser.integer(capture(text, ~r/Drive offset:\s*(-?\d+)/)),
      "secure" => if(text =~ ~r/^Ultra::/m, do: true),
      "gap_handling" => nil,
      "range" => false,
      "toc" => Enum.map(tracks, &elem(&1, 0)),
      "tracks" => Enum.map(tracks, &elem(&1, 1))
    }
  end

  # Each "Track N:" line with the indented lines under it.
  defp blocks(lines) do
    lines
    |> Enum.chunk_while(
      nil,
      fn line, block ->
        cond do
          match = Regex.run(@track, line) -> emit(block, {match, []})
          block && String.starts_with?(line, " ") -> {:cont, add(block, String.trim(line))}
          true -> emit(block, nil)
        end
      end,
      fn block -> emit(block, nil) end
    )
    |> Enum.map(fn {[_, number, from, to, filename], body} ->
      number = String.to_integer(number)

      entry = %{
        "track" => number,
        "start" => String.to_integer(from),
        "end" => String.to_integer(to) - 1
      }

      {entry, track(number, filename, Enum.reverse(body))}
    end)
  end

  defp emit(nil, next), do: {:cont, next}
  defp emit(block, next), do: {:cont, block, next}

  defp add({match, body}, line), do: {match, [line | body]}

  defp track(number, filename, body) do
    text = Enum.join(body, "\n")
    {ar_version, ar} = accuraterip_crc(text)

    track = %{
      "number" => number,
      "filename" => Parser.basename(filename),
      "test_crc" => nil,
      "copy_crc" => Parser.hex(capture(text, ~r/\bCRC32:\s*([0-9A-Fa-f]{8})/)),
      "ar_v1" => if(ar_version == "1", do: ar),
      "ar_v2" => if(ar_version == "2", do: ar),
      "accuraterip" => accuraterip(text, ar_version),
      "copy_ok" => true
    }

    Map.put(track, "problems", Parser.problems(track, Enum.filter(body, &(&1 =~ @problem))))
  end

  defp accuraterip_crc(text) do
    case Regex.run(~r/AccurateRip CRC:\s*([0-9A-Fa-f]{8}) \(CRCv([12])\)/, text) do
      [_, crc, version] -> {version, String.upcase(crc)}
      nil -> {nil, nil}
    end
  end

  defp accuraterip(text, version) do
    case Regex.run(~r/^AccurateRip: (\w+)(?: \(confidence (\d+)\))?/m, text) do
      [_, verdict | confidence] ->
        %{
          "status" => if(verdict == "Accurate", do: "accurate", else: "inaccurate"),
          "confidence" => Parser.integer(List.first(confidence)),
          "version" => if(version, do: String.to_integer(version))
        }

      nil ->
        nil
    end
  end

  defp drive(text) do
    with name when is_binary(name) <- capture(text, ~r/Ripping with drive '[^\[]*\[([^\]]+)\]/) do
      name |> String.split() |> Enum.join(" ")
    end
  end

  defp capture(text, regex) do
    case Regex.run(regex, text) do
      [_, found] -> found
      nil -> nil
    end
  end
end
