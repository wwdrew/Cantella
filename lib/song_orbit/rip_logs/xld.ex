defmodule SongOrbit.RipLogs.XLD do
  @moduledoc "Reads an X Lossless Decoder log."

  alias SongOrbit.RipLogs.Parser

  # Statistics that mean the audio may be wrong; jitter "maybe fixed" doesn't.
  @errors [
    "Read error",
    "Skipped (treated as error)",
    "Inconsistency in error sectors",
    "Damaged sector count"
  ]

  def parse(text) do
    lines = text |> String.replace("\r\n", "\n") |> String.split("\n")
    {head, blocks} = blocks(lines)
    all = Map.get(blocks, :all, [])

    %{
      "ripper" => "XLD",
      "version" => version(hd(lines)),
      "language" => "en",
      "ripped_at" => after_prefix(head, "XLD extraction logfile from "),
      "drive" => field(head, "Used drive"),
      "read_offset" => Parser.integer(field(head, "Read offset correction")),
      "secure" => secure(field(head, "Ripper mode")),
      "gap_handling" => field(head, "Gap status"),
      # A whole-disc rip names its one file under "All Tracks".
      "range" => field(all, "Filename") != nil,
      "toc" => toc(head),
      "tracks" =>
        blocks
        |> Enum.filter(&is_integer(elem(&1, 0)))
        |> Enum.sort()
        |> Enum.map(fn {n, body} -> track(n, body, accuraterip_summary(head, n)) end)
    }
  end

  defp version(line) do
    case String.split(line) do
      ["X", "Lossless", "Decoder", "version" | rest] -> Enum.join(rest, " ")
      _ -> nil
    end
  end

  # The header, then "All Tracks" and each "Track NN" block.
  defp blocks(lines) do
    {head, rest} = Enum.split_while(lines, &(not block_start?(&1)))

    blocks =
      rest
      |> Enum.chunk_while(
        nil,
        fn line, acc ->
          if block_start?(line) do
            next = {block_key(line), []}
            if acc, do: {:cont, rev(acc), next}, else: {:cont, next}
          else
            {key, body} = acc
            {:cont, {key, [line | body]}}
          end
        end,
        fn
          nil -> {:cont, nil}
          acc -> {:cont, rev(acc), nil}
        end
      )
      |> Map.new()

    {head, blocks}
  end

  defp rev({key, body}), do: {key, Enum.reverse(body)}

  defp block_start?(line), do: line == "All Tracks" or Regex.match?(~r/^Track \d+$/, line)

  defp block_key("All Tracks"), do: :all
  defp block_key("Track " <> n), do: String.to_integer(n)

  defp after_prefix(lines, prefix) do
    Enum.find_value(lines, fn line ->
      if String.starts_with?(line, prefix),
        do: String.trim(String.replace_prefix(line, prefix, ""))
    end)
  end

  defp field(lines, label) do
    Enum.find_value(lines, fn line ->
      case String.split(line, " : ", parts: 2) do
        [key, value] -> if String.trim(key) == label, do: String.trim(value)
        _ -> nil
      end
    end)
  end

  defp secure(nil), do: nil
  defp secure(mode), do: not String.contains?(String.downcase(mode), "burst")

  @toc_row ~r/^\s*(\d+)\s*\|\s*[\d:.]+\s*\|\s*[\d:.]+\s*\|\s*(\d+)\s*\|\s*(\d+)\s*$/

  defp toc(lines) do
    for line <- lines, [_, track, first, last] <- [Regex.run(@toc_row, line)] do
      %{
        "track" => String.to_integer(track),
        "start" => String.to_integer(first),
        "end" => String.to_integer(last)
      }
    end
  end

  defp accuraterip_summary(head, n) do
    label = "Track " <> String.pad_leading(Integer.to_string(n), 2, "0")
    field(head, label)
  end

  defp track(n, body, summary) do
    verdict =
      Enum.find_value(body, fn line ->
        trimmed = String.trim(line)
        if String.starts_with?(trimmed, "->"), do: String.trim_leading(trimmed, "->")
      end) || summary

    track = %{
      "number" => n,
      "filename" => Parser.basename(field(body, "Filename")),
      "test_crc" => Parser.hex(field(body, "CRC32 hash (test run)")),
      "copy_crc" => Parser.hex(field(body, "CRC32 hash")),
      "copy_crc_skip_zero" => Parser.hex(field(body, "CRC32 hash (skip zero)")),
      "ar_v1" => Parser.hex(field(body, "AccurateRip v1 signature")),
      "ar_v2" => Parser.hex(field(body, "AccurateRip v2 signature")),
      "accuraterip" => accuraterip(verdict),
      "copy_ok" => true
    }

    written =
      for label <- @errors,
          count = Parser.integer(field(body, label)),
          count && count > 0 do
        "#{label}: #{count}"
      end

    Map.put(track, "problems", Parser.problems(track, written))
  end

  defp accuraterip(nil), do: nil

  defp accuraterip(text) do
    confidence =
      case Regex.run(~r/confidence (\d+)(?:\+(\d+))?/, text) do
        [_, a, b] -> String.to_integer(a) + String.to_integer(b)
        [_, a] -> String.to_integer(a)
        nil -> nil
      end

    version = if String.contains?(text, "v2"), do: 2, else: 1

    cond do
      String.starts_with?(text, "Accurately ripped") or String.starts_with?(text, "OK") ->
        %{"status" => "accurate", "confidence" => confidence, "version" => version}

      String.contains?(text, "not present") or String.starts_with?(text, "Not Found") ->
        %{"status" => "not_present"}

      true ->
        %{"status" => "inaccurate", "confidence" => confidence, "version" => version}
    end
  end
end
