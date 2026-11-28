defmodule Cantella.RipLogs.EAC do
  @moduledoc """
  Reads an Exact Audio Copy log session. EAC writes its logs in the
  language it runs in, so a log is translated to English first, by the
  tables of the OPSnet Logchecker (in `priv/rip_logs/eac_languages`).
  """

  alias Cantella.RipLogs.Parser

  # Found when used, not when compiled: a release is built in one place and
  # run from another.
  @external_resource Path.join(__DIR__, "../../../priv/rip_logs/eac_languages/master.json")

  defp dir, do: Path.join(:code.priv_dir(:cantella), "rip_logs/eac_languages")

  @doc "The language code of an EAC log, or nil when the text isn't one."
  def language(text) do
    Enum.find_value(languages(), fn {code, %{"eac_strings" => strings}} ->
      lowered = String.downcase(text)
      if Enum.any?(strings, &String.contains?(lowered, String.downcase(&1))), do: code
    end)
  end

  defp languages do
    cached(:languages, fn ->
      dir()
      |> Path.join("master.json")
      |> File.read!()
      |> Jason.decode!()
      |> Enum.sort_by(fn {code, _} -> {code != "en", code} end)
    end)
  end

  defp table(code) do
    cached({:table, code}, fn ->
      case File.read(Path.join(dir(), "#{code}.json")) do
        {:ok, json} -> json |> Jason.decode!(objects: :ordered_objects) |> Enum.to_list()
        _ -> []
      end
    end)
  end

  defp cached(key, fun) do
    key = {__MODULE__, key}

    case :persistent_term.get(key, nil) do
      nil -> tap(fun.(), &:persistent_term.put(key, &1))
      value -> value
    end
  end

  @doc "Translates an EAC log's own words into English."
  def translate(text, "en"), do: text

  def translate(text, code) do
    english = Map.new(table("en"))

    Enum.reduce(table(code), text, fn {key, value}, text ->
      case english[key] do
        target when is_binary(target) and target != "" ->
          # Case matters only for the first few strings ("Yes", "No").
          flags = if String.to_integer(key) > 16, do: "iu", else: "u"

          value
          |> List.wrap()
          |> Enum.reduce(text, fn word, text ->
            Regex.replace(Regex.compile!(Regex.escape(word), flags), text, target)
          end)

        _ ->
          text
      end
    end)
  end

  @doc "Parses one session of an EAC log."
  def parse(text) do
    code = language(text) || "en"
    english = translate(text, code)
    lines = english |> String.split("\n") |> Enum.map(&String.trim_trailing/1)

    %{
      "ripper" => "EAC",
      "version" => version(lines),
      "language" => code,
      "ripped_at" => after_prefix(lines, "EAC extraction logfile from "),
      "drive" => drive(field(lines, "Used drive")),
      "read_offset" => Parser.integer(field(lines, "Read offset correction")),
      "secure" => secure(field(lines, "Read mode")),
      "gap_handling" => field(lines, "Gap handling"),
      "crc_counts_silence" => field(lines, "Null samples used in CRC calculations") != "No",
      "range" => Enum.any?(lines, &(String.trim(&1) == "Range status and errors")),
      "toc" => toc(lines),
      "tracks" => tracks(lines),
      "image" => image(lines)
    }
  end

  # A whole-disc rip's one file, from its "Selected range" block.
  defp image(lines) do
    case Enum.drop_while(lines, &(String.trim(&1) != "Selected range")) do
      [] ->
        nil

      [_ | rest] ->
        body = rest |> Enum.map(&String.trim/1) |> Enum.take_while(&(not summary?(&1)))
        body |> track_fields(0) |> Map.delete("number")
    end
  end

  defp version(lines) do
    Enum.find_value(lines, fn line ->
      case Regex.run(~r/^Exact Audio Copy (V\S+(?: (?:beta|prebeta) \S+)?)/u, line) do
        [_, version] -> version
        nil -> nil
      end
    end)
  end

  defp after_prefix(lines, prefix) do
    Enum.find_value(lines, fn line ->
      if String.starts_with?(line, prefix),
        do: line |> String.replace_prefix(prefix, "") |> clean()
    end)
  end

  # Some translations leave the label's colon before the value.
  defp clean(value), do: value |> String.trim() |> String.trim_leading(":") |> String.trim()

  # "Label   : value" at the start of a line.
  defp field(lines, label) do
    Enum.find_value(lines, fn line ->
      case String.split(line, ":", parts: 2) do
        [key, value] -> if String.trim(key) == label, do: clean(value)
        _ -> nil
      end
    end)
  end

  defp drive(nil), do: nil
  defp drive(value), do: value |> String.split(~r/\s+Adapter:/u) |> hd() |> String.trim()

  defp secure(nil), do: nil
  defp secure(mode), do: String.starts_with?(mode, "Secure")

  @toc_row ~r/^\s*(\d+)\s*\|\s*[\d:.]+\s*\|\s*[\d:.]+\s*\|\s*(\d+)\s*\|\s*(\d+)\s*$/u

  defp toc(lines) do
    for line <- lines, [_, track, first, last] <- [Regex.run(@toc_row, line)] do
      %{
        "track" => String.to_integer(track),
        "start" => String.to_integer(first),
        "end" => String.to_integer(last)
      }
    end
  end

  # Each "Track  N" block up to the next, or to the log's summary.
  defp tracks(lines) do
    lines
    |> Enum.chunk_while(
      nil,
      fn line, acc ->
        cond do
          match = Regex.run(~r/^Track\s+(\d+)$/u, String.trim(line)) ->
            next = {String.to_integer(Enum.at(match, 1)), []}
            if acc, do: {:cont, acc, next}, else: {:cont, next}

          acc && summary?(line) ->
            {:cont, acc, nil}

          acc ->
            {n, body} = acc
            {:cont, {n, [String.trim(line) | body]}}

          true ->
            {:cont, nil}
        end
      end,
      fn
        nil -> {:cont, nil}
        acc -> {:cont, acc, nil}
      end
    )
    |> Enum.map(fn {n, body} -> track(n, Enum.reverse(body)) end)
  end

  defp summary?(line) do
    trimmed = String.trim(line)

    trimmed in [
      "All tracks accurately ripped",
      "No errors occurred",
      "End of status report",
      "There were errors",
      "Some tracks could not be verified as accurate",
      "No tracks could be verified as accurate",
      "None of the tracks are present in the AccurateRip database"
    ] or String.starts_with?(trimmed, "AccurateRip summary") or
      String.starts_with?(trimmed, "---- CUETools DB Plugin") or
      String.starts_with?(trimmed, "==== ")
  end

  defp track(number, body), do: track_fields(body, number)

  defp track_fields(body, number) do
    value = fn prefix ->
      Enum.find_value(body, fn line ->
        if String.starts_with?(line, prefix),
          do: line |> String.replace_prefix(prefix, "") |> String.trim()
      end)
    end

    {accuraterip, local} = accuraterip(body)

    track = %{
      "number" => number,
      "filename" => Parser.basename(value.("Filename ")),
      "test_crc" => Parser.hex(value.("Test CRC ")),
      "copy_crc" => Parser.hex(value.("Copy CRC ")),
      "ar_v1" => local[1],
      "ar_v2" => local[2],
      "accuraterip" => accuraterip,
      "copy_ok" => Enum.member?(body, "Copy OK")
    }

    written =
      Enum.filter(body, fn line ->
        Enum.any?(
          [
            "Suspicious position",
            "Timing problem",
            "Missing samples",
            "Too many samples",
            "File write error",
            "Copy aborted"
          ],
          &String.starts_with?(line, &1)
        )
      end)

    Map.put(track, "problems", Parser.problems(track, written))
  end

  # What AccurateRip said, and the checksum EAC computed for the version
  # it named ("(AR v2)"; v1 when it names none).
  defp accuraterip(body) do
    Enum.reduce(body, {nil, %{}}, fn line, {said, local} ->
      version = if String.contains?(line, "(AR v2)"), do: 2, else: 1

      confidence =
        with [_, n] <- Regex.run(~r/\(confidence (\d+)\)/u, line), do: String.to_integer(n)

      crc = with [_, crc] <- Regex.run(~r/\[([0-9A-Fa-f]{8})\]/u, line), do: String.upcase(crc)

      cond do
        String.starts_with?(line, "Accurately ripped") ->
          {best(said, %{"status" => "accurate", "confidence" => confidence, "version" => version}),
           Map.put(local, version, crc)}

        String.starts_with?(line, "Cannot be verified as accurate") or
            String.starts_with?(line, "Not accurately ripped") ->
          {best(said, %{
             "status" => "inaccurate",
             "confidence" => confidence,
             "version" => version
           }), Map.put(local, version, crc)}

        String.starts_with?(line, "Track not present in AccurateRip database") ->
          {best(said, %{"status" => "not_present"}), local}

        true ->
          {said, local}
      end
    end)
  end

  # Accurate in either version beats the other's verdict.
  defp best(%{"status" => "accurate"} = said, _new), do: said
  defp best(_said, new), do: new
end
