defmodule Cantella.RipLogs.Databases do
  @moduledoc """
  AccurateRip and CTDB (#22, decision 5): what other people's rips of the
  same pressing came to, looked up by the disc's table of contents. Only
  the table of contents is sent, never audio or file names.

    * AccurateRip's entry for a disc is binary: one or more submissions,
      each with every track's AccurateRip checksum (v1 or v2) and how many
      rips agreed on it.
    * CTDB's is XML: entries, each with every track's CRC32 (`Checksums`'
      `"ctdb_crc"`) and how many rips agreed.

  Both are free; requests go one at a time, naming Cantella.
  """

  import Bitwise

  @version Mix.Project.config()[:version]

  ## Disc IDs

  @doc """
  The table of contents as sent: the audio tracks first, then any data
  track (an enhanced CD's, last), with each entry's start sector.
  """
  def split(toc, audio_tracks) do
    audio_tracks = audio_tracks || length(toc)
    Enum.split(toc, audio_tracks)
  end

  @doc "Where the disc's AccurateRip entry is."
  def accuraterip_path(toc, audio_tracks) do
    {audio, _data} = split(toc, audio_tracks)
    leadout = List.last(toc)["end"] + 1
    count = length(audio)

    id1 = Enum.sum(Enum.map(audio, & &1["start"])) + leadout &&& 0xFFFFFFFF

    id2 =
      audio
      |> Enum.with_index(1)
      |> Enum.map(fn {t, n} -> max(t["start"], 1) * n end)
      |> Enum.sum()
      |> Kernel.+(leadout * (count + 1))
      |> band(0xFFFFFFFF)

    [h1, h2, h3] = id1 |> hex() |> String.slice(-3, 3) |> String.graphemes() |> Enum.reverse()

    "#{h1}/#{h2}/#{h3}/dBAR-#{String.pad_leading("#{count}", 3, "0")}-#{hex(id1)}-#{hex(id2)}-#{hex(cddb_id(toc))}.bin"
  end

  @doc "The freedb disc ID, over every track, data ones too."
  def cddb_id(toc) do
    leadout = List.last(toc)["end"] + 1
    n = toc |> Enum.map(&digit_sum(div(&1["start"] + 150, 75))) |> Enum.sum()
    seconds = div(leadout, 75) - div(hd(toc)["start"], 75)
    rem(n, 0xFF) <<< 24 ||| seconds <<< 8 ||| length(toc)
  end

  defp digit_sum(0), do: 0
  defp digit_sum(n), do: rem(n, 10) + digit_sum(div(n, 10))

  defp hex(n), do: n |> Integer.to_string(16) |> String.downcase() |> String.pad_leading(8, "0")

  # An enhanced CD's data track is in a second session, which starts
  # 11400 sectors after the first one's lead-out.
  @session_gap 11_400

  @doc """
  The table of contents as MusicBrainz takes it: first and last audio
  track, the lead-out, then each audio track's start, all as absolute
  sectors (the 150-sector pregap added). An enhanced CD's data track is
  left out, and the audio session ends where it began.
  """
  def musicbrainz_toc(toc, audio_tracks) do
    {audio, data} = split(toc, audio_tracks)

    leadout =
      case data do
        [] -> List.last(audio)["end"] + 1
        [first | _] -> first["start"] - @session_gap
      end

    [hd(audio)["track"], List.last(audio)["track"], leadout + 150] ++
      Enum.map(audio, &(&1["start"] + 150))
  end

  @doc """
  The MusicBrainz disc ID: SHA-1 over the table of contents in hex,
  every one of 99 track slots filled, in MusicBrainz's URL-safe Base64.
  """
  def musicbrainz_disc_id(toc, audio_tracks) do
    [first, last, leadout | starts] = musicbrainz_toc(toc, audio_tracks)
    slots = starts ++ List.duplicate(0, 99 - length(starts))

    text =
      hex(first, 2) <> hex(last, 2) <> hex(leadout, 8) <> Enum.map_join(slots, &hex(&1, 8))

    :crypto.hash(:sha, text)
    |> Base.encode64()
    |> String.replace(["+", "/", "="], fn
      "+" -> "."
      "/" -> "_"
      "=" -> "-"
    end)
  end

  defp hex(n, width), do: n |> Integer.to_string(16) |> String.pad_leading(width, "0")

  @doc "The table of contents as CTDB writes it: starts, data tracks marked, then the length."
  def ctdb_toc(toc, audio_tracks) do
    {audio, data} = split(toc, audio_tracks)

    Enum.map(audio, &"#{&1["start"]}") ++
      Enum.map(data, &"-#{&1["start"]}") ++ ["#{List.last(toc)["end"] + 1}"]
  end

  ## Lookups

  @doc """
  AccurateRip's submissions for the disc: each a list of `%{"crc",
  "confidence"}` by track. `{:error, :not_found}` when it doesn't know
  the pressing.
  """
  def accuraterip(toc, audio_tracks) do
    [
      base_url: "http://www.accuraterip.com/accuraterip/",
      url: accuraterip_path(toc, audio_tracks),
      decode_body: false
    ]
    |> request()
    |> case do
      {:ok, body} when is_binary(body) and body != "" -> {:ok, parse_accuraterip(body)}
      {:ok, _} -> {:error, :not_found}
      error -> error
    end
  end

  @doc false
  def parse_accuraterip(<<count, _id1::32, _id2::32, _cddb::32, rest::binary>>) do
    size = count * 9

    case rest do
      <<tracks::binary-size(size), more::binary>> ->
        submission =
          for <<confidence, crc::little-32, _frame450::32 <- tracks>> do
            %{"crc" => String.upcase(hex(crc)), "confidence" => confidence}
          end

        [submission | parse_accuraterip(more)]

      _ ->
        []
    end
  end

  def parse_accuraterip(_rest), do: []

  @doc """
  CTDB's entries for exactly this table of contents: each `%{"confidence",
  "stride", "track_crcs"}`. `{:error, :not_found}` when it has none.
  """
  def ctdb(toc, audio_tracks) do
    [
      base_url: "https://db.cue.tools",
      url: "/lookup2.php",
      params: [
        version: 3,
        ctdb: 1,
        fuzzy: 0,
        metadata: "none",
        toc: Enum.join(ctdb_toc(toc, audio_tracks), ":")
      ],
      decode_body: false
    ]
    |> request()
    |> case do
      {:ok, body} when is_binary(body) ->
        case parse_ctdb(body) do
          [] -> {:error, :not_found}
          entries -> {:ok, entries}
        end

      error ->
        error
    end
  end

  @doc false
  def parse_ctdb(xml) do
    for [_, attrs] <- Regex.scan(~r/<entry\s([^>]*)\/?>/, xml) do
      fields =
        Map.new(Regex.scan(~r/(\w+)="([^"]*)"/, attrs, capture: :all_but_first), &List.to_tuple/1)

      %{
        "confidence" => String.to_integer(fields["confidence"] || "0"),
        "stride" => String.to_integer(fields["stride"] || "0"),
        "track_crcs" =>
          (fields["trackcrcs"] || "")
          |> String.split(" ", trim: true)
          |> Enum.map(&String.upcase/1)
      }
    end
  end

  defp request(options) do
    contact = Cantella.MusicBrainz.contact()
    agent = if contact, do: "Cantella/#{@version} ( #{contact} )", else: "Cantella/#{@version}"

    options
    |> Keyword.merge(headers: [user_agent: agent], receive_timeout: 15_000)
    |> Keyword.merge(Application.get_env(:cantella, :rip_databases, [])[:req_options] || [])
    |> Req.request()
    |> case do
      {:ok, %Req.Response{status: 200, body: body}} -> {:ok, body}
      {:ok, %Req.Response{status: 404}} -> {:error, :not_found}
      {:ok, %Req.Response{}} -> {:error, :unavailable}
      {:error, _exception} -> {:error, :unavailable}
    end
  end
end
