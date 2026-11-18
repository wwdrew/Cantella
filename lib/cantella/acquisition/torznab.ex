defmodule Cantella.Acquisition.Torznab do
  @moduledoc """
  Reads Torznab and Newznab search answers, the RSS indexers and
  Prowlarr return: one `Result` per item, with the `torznab:attr` or
  `newznab:attr` values (seeders, size, categories, info hash).
  """

  alias Cantella.Acquisition.Result

  @doc """
  `{:ok, [Result]}`, or `{:error, message}` for an indexer's error answer
  or something that isn't Torznab.
  """
  def parse(xml, protocol) do
    case Saxy.SimpleForm.parse_string(xml) do
      {:ok, {"error", attrs, _}} ->
        {:error, attr(attrs, "description") || "error #{attr(attrs, "code")}"}

      {:ok, {"rss", _, children}} ->
        items =
          for {"channel", _, channel} <- children,
              {"item", _, item} <- channel,
              result = result(item, protocol),
              do: result

        {:ok, items}

      {:ok, _} ->
        {:error, "didn't answer with search results"}

      {:error, _} ->
        {:error, "didn't answer with search results"}
    end
  end

  defp result(item, protocol) do
    text = fn name ->
      Enum.find_value(item, fn
        {^name, _, kids} -> content(kids)
        _ -> nil
      end)
    end

    attrs =
      for {name, attrs, _} <- item,
          name in ["torznab:attr", "newznab:attr", "attr"],
          reduce: %{} do
        acc ->
          key = attr(attrs, "name")
          value = attr(attrs, "value")

          if key == "category",
            do: Map.update(acc, "category", [value], &(&1 ++ [value])),
            else: Map.put_new(acc, key, value)
      end

    enclosure =
      Enum.find_value(item, fn
        {"enclosure", attrs, _} -> attrs
        _ -> nil
      end) || []

    title = text.("title")
    link = attr(enclosure, "url") || text.("link")

    if title && link do
      categories =
        (attrs["category"] || List.wrap(text.("category")))
        |> Enum.flat_map(&List.wrap(integer(&1)))

      magnet = attrs["magneturl"] || if(String.starts_with?(link, "magnet:"), do: link)

      %Result{
        guid: text.("guid") || link,
        title: String.trim(title),
        protocol: protocol,
        size:
          integer(attrs["size"]) || integer(text.("size")) || integer(attr(enclosure, "length")),
        seeders: integer(attrs["seeders"]),
        leechers: leechers(attrs),
        grabs: integer(attrs["grabs"]),
        published_at: date(text.("pubDate")),
        download_url: link,
        magnet_url: magnet,
        info_hash: attrs["infohash"] && String.downcase(attrs["infohash"]),
        info_url: text.("comments") || text.("guid"),
        categories: categories
      }
    end
  end

  # Torznab's peers counts seeders too.
  defp leechers(attrs) do
    case {integer(attrs["peers"]), integer(attrs["seeders"])} do
      {nil, _} -> integer(attrs["leechers"])
      {peers, nil} -> peers
      {peers, seeders} -> max(peers - seeders, 0)
    end
  end

  defp content(kids) do
    kids
    |> Enum.filter(&is_binary/1)
    |> Enum.join()
    |> String.trim()
    |> case do
      "" -> nil
      text -> text
    end
  end

  defp attr(attrs, name),
    do:
      Enum.find_value(attrs, fn
        {^name, v} -> v
        _ -> nil
      end)

  defp integer(nil), do: nil

  defp integer(value) do
    case Integer.parse(String.trim(value)) do
      {n, _} -> n
      :error -> nil
    end
  end

  # RSS dates: "Tue, 17 Nov 2026 10:00:00 +0000".
  @months ~w(Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec)

  defp date(nil), do: nil

  defp date(value) do
    with [_, day, month, year, time, zone] <-
           Regex.run(~r/(\d{1,2}) (\w{3}) (\d{4}) (\d{2}:\d{2}:\d{2}) ([+-]\d{4}|\w+)/, value),
         index when is_integer(index) <- Enum.find_index(@months, &(&1 == month)),
         {:ok, naive} <-
           NaiveDateTime.from_iso8601(
             "#{year}-#{pad(index + 1)}-#{pad(String.to_integer(day))}T#{time}"
           ) do
      naive |> DateTime.from_naive!("Etc/UTC") |> DateTime.add(-offset(zone), :second)
    else
      _ -> nil
    end
  end

  defp pad(n), do: n |> Integer.to_string() |> String.pad_leading(2, "0")

  defp offset(<<sign, hh::binary-2, mm::binary-2>>) when sign in [?+, ?-] do
    seconds = String.to_integer(hh) * 3600 + String.to_integer(mm) * 60
    if sign == ?-, do: -seconds, else: seconds
  end

  defp offset(_zone), do: 0
end
