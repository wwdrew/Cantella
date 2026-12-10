defmodule Cantella.RipLogs.Parser do
  @moduledoc """
  Reads a rip log (#22, decision 2): EAC (in any of its languages), XLD,
  whipper or dBpoweramp, recognised by its header; any other file is
  `:not_a_log`. Each log gives one or more sessions (EAC and dBpoweramp
  append re-rips to the same file), each a map:

    * `"ripper"`, `"version"`, `"language"`, `"signature"` (`"signed"`,
      `"edited"` or `"unsigned"`), `"ripped_at"` as the log words it
    * `"drive"`, `"read_offset"`, `"secure"`, `"gap_handling"`
    * `"range"`: true when the whole disc was ripped to one file
    * `"toc"`: `%{"track", "start", "end"}` in sectors
    * `"tracks"`: per track `"number"`, `"filename"`, `"test_crc"`,
      `"copy_crc"`, `"ar_v1"` and `"ar_v2"` (the AccurateRip checksums the
      ripper computed), `"accuraterip"` (what the database said at the
      time) and `"problems"`
  """

  alias Cantella.RipLogs.{DBpoweramp, EAC, Signature, Whipper, XLD}

  @doc "Parses a log file's bytes."
  def parse(bytes) when is_binary(bytes) do
    text = decode(bytes)

    cond do
      String.starts_with?(text, "X Lossless Decoder version") ->
        {:ok, [XLD.parse(text) |> Map.put("signature", to_string(Signature.xld(text)))]}

      String.starts_with?(text, "Log created by: whipper") ->
        {:ok, [Whipper.parse(text) |> Map.put("signature", to_string(Signature.whipper(text)))]}

      DBpoweramp.log?(text) ->
        # dBpoweramp signs nothing.
        case DBpoweramp.sessions(text) do
          [] -> :not_a_log
          sessions -> {:ok, Enum.map(sessions, &Map.put(&1, "signature", "unsigned"))}
        end

      EAC.language(text) ->
        text = normalise(text)

        sessions =
          for {session, status} <- Signature.eac_sessions(text),
              EAC.language(session) do
            session |> EAC.parse() |> Map.put("signature", to_string(status))
          end

        if sessions == [], do: :not_a_log, else: {:ok, sessions}

      true ->
        :not_a_log
    end
  end

  # EAC writes UTF-16 with a byte-order mark; others write UTF-8. A log
  # that's neither is read as Latin-1, so it's never unreadable.
  @doc false
  def decode(<<0xFF, 0xFE, rest::binary>>), do: utf16(rest, :little)
  def decode(<<0xFE, 0xFF, rest::binary>>), do: utf16(rest, :big)
  def decode(<<0xEF, 0xBB, 0xBF, rest::binary>>), do: decode(rest)

  def decode(bytes) do
    if String.valid?(bytes),
      do: bytes,
      else: :unicode.characters_to_binary(bytes, :latin1)
  end

  defp utf16(bytes, endian) do
    case :unicode.characters_to_binary(bytes, {:utf16, endian}) do
      text when is_binary(text) -> text
      {_, text, _} -> text
    end
  end

  # Line ends simplified (the signature ignores them), cut at a NUL.
  defp normalise(text) do
    text = String.replace(text, "\r\n", "\n")

    case :binary.match(text, <<0>>) do
      {at, _} -> binary_part(text, 0, at)
      :nomatch -> text
    end
  end

  ## Shared by the rippers' parsers

  @doc false
  def hex(nil), do: nil

  def hex(value) do
    case Regex.run(~r/\b([0-9A-Fa-f]{8})\b/, value) do
      [_, crc] -> String.upcase(crc)
      nil -> nil
    end
  end

  @doc false
  def integer(nil), do: nil

  def integer(value) do
    case Integer.parse(String.trim(value)) do
      {n, _} -> n
      :error -> nil
    end
  end

  @doc "A path's file name, whichever separator it was written with."
  def basename(nil), do: nil
  def basename(path), do: path |> String.split(["\\", "/"]) |> List.last() |> String.trim()

  @doc false
  # Problems a track's numbers show, beside those the ripper wrote.
  def problems(track, written) do
    differ =
      if track["test_crc"] && track["copy_crc"] && track["test_crc"] != track["copy_crc"],
        do: ["Test and Copy CRCs differ"],
        else: []

    differ ++ written
  end
end
