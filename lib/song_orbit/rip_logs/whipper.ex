defmodule SongOrbit.RipLogs.Whipper do
  @moduledoc """
  Reads a whipper log. It's YAML, but only its plain shape is needed:
  top-level sections, numbered entries under them, and `key: value` lines,
  so it's read by indentation instead.
  """

  alias SongOrbit.RipLogs.Parser

  def parse(text) do
    lines = text |> String.replace("\r\n", "\n") |> String.split("\n")
    sections = sections(lines)
    ripping = Map.get(sections, "Ripping phase information", [])

    %{
      "ripper" => "whipper",
      "version" => version(field(lines, "Log created by")),
      "language" => "en",
      "ripped_at" => field(lines, "Log creation date"),
      "drive" => field(ripping, "Drive"),
      "read_offset" => Parser.integer(field(ripping, "Read offset correction")),
      # whipper only rips with cdparanoia, in its secure mode.
      "secure" => true,
      "gap_handling" => field(ripping, "Gap detection"),
      "range" => false,
      "toc" =>
        for {n, body} <- entries(Map.get(sections, "TOC", [])) do
          %{
            "track" => n,
            "start" => Parser.integer(field(body, "Start sector")),
            "end" => Parser.integer(field(body, "End sector"))
          }
        end,
      "tracks" =>
        for {n, body} <- entries(Map.get(sections, "Tracks", [])) do
          track(n, body)
        end
    }
  end

  defp version(nil), do: nil
  defp version("whipper " <> rest), do: rest |> String.split(" ") |> hd()
  defp version(other), do: other

  # Lines under each unindented "Name:" line.
  defp sections(lines) do
    lines
    |> Enum.chunk_while(
      nil,
      fn line, acc ->
        cond do
          Regex.match?(~r/^[A-Za-z][^:]*:\s*$/, line) ->
            next = {String.trim_trailing(line, ":") |> String.trim(), []}
            if acc, do: {:cont, rev(acc), next}, else: {:cont, next}

          Regex.match?(~r/^\S/, line) ->
            if acc, do: {:cont, rev(acc), nil}, else: {:cont, nil}

          acc ->
            {name, body} = acc
            {:cont, {name, [line | body]}}

          true ->
            {:cont, nil}
        end
      end,
      fn
        nil -> {:cont, nil}
        acc -> {:cont, rev(acc), nil}
      end
    )
    |> Map.new()
  end

  defp rev({key, body}), do: {key, Enum.reverse(body)}

  # "  N:" entries in a section, each with its lines.
  defp entries(lines) do
    lines
    |> Enum.chunk_while(
      nil,
      fn line, acc ->
        case Regex.run(~r/^  (\d+):\s*$/, line) do
          [_, n] ->
            next = {String.to_integer(n), []}
            if acc, do: {:cont, rev(acc), next}, else: {:cont, next}

          nil ->
            case acc do
              {n, body} -> {:cont, {n, [line | body]}}
              nil -> {:cont, nil}
            end
        end
      end,
      fn
        nil -> {:cont, nil}
        acc -> {:cont, rev(acc), nil}
      end
    )
  end

  defp field(lines, key) do
    Enum.find_value(lines, fn line ->
      case String.split(String.trim(line), ": ", parts: 2) do
        [^key, value] -> unquote_value(value)
        _ -> nil
      end
    end)
  end

  defp unquote_value(value), do: value |> String.trim() |> String.trim("'") |> String.trim("\"")

  # The lines of "AccurateRip vN:" in a track entry.
  defp nested(lines, key) do
    lines
    |> Enum.drop_while(&(String.trim(&1) != key <> ":"))
    |> Enum.drop(1)
    |> Enum.take_while(&String.starts_with?(&1, "      "))
  end

  defp track(n, body) do
    v1 = nested(body, "AccurateRip v1")
    v2 = nested(body, "AccurateRip v2")
    status = field(body, "Status")

    track = %{
      "number" => n,
      "filename" => Parser.basename(field(body, "Filename")),
      "test_crc" => Parser.hex(field(body, "Test CRC")),
      "copy_crc" => Parser.hex(field(body, "Copy CRC")),
      "ar_v1" => Parser.hex(field(v1, "Local CRC")),
      "ar_v2" => Parser.hex(field(v2, "Local CRC")),
      "accuraterip" => accuraterip(v2, 2) |> better(accuraterip(v1, 1)),
      "copy_ok" => status == "Copy OK"
    }

    written = if status && status != "Copy OK", do: [status], else: []
    Map.put(track, "problems", Parser.problems(track, written))
  end

  defp accuraterip([], _version), do: nil

  defp accuraterip(lines, version) do
    result = field(lines, "Result") || ""
    confidence = Parser.integer(field(lines, "Confidence"))

    cond do
      String.contains?(result, "exact match") ->
        %{"status" => "accurate", "confidence" => confidence, "version" => version}

      String.contains?(result, "not present") ->
        %{"status" => "not_present"}

      true ->
        %{"status" => "inaccurate", "confidence" => confidence, "version" => version}
    end
  end

  defp better(%{"status" => "accurate"} = a, _), do: a
  defp better(_, %{"status" => "accurate"} = b), do: b
  defp better(nil, b), do: b
  defp better(a, _), do: a
end
