defmodule Cantella.ArtistProfiles.Wikimedia do
  @moduledoc """
  Wikidata, Wikipedia and Wikimedia Commons, which need no key. An artist's
  Wikidata ID (MusicBrainz links it) leads to their English Wikipedia page
  and to a photo on Commons. Answers are `{:ok, value}`, `{:error,
  :not_found}` or `{:error, :unavailable}`.
  """

  alias Cantella.Artwork.Client

  @doc "The Wikidata ID in a MusicBrainz artist's relations, or nil."
  def wikidata_id(relations) do
    Enum.find_value(relations || [], fn
      %{"type" => "wikidata", "url" => %{"resource" => url}} ->
        case Regex.run(~r{/(Q\d+)\z}, url) do
          [_, id] -> id
          _ -> nil
        end

      _ ->
        nil
    end)
  end

  @doc "What Wikidata holds: `%{photo: file name or nil, wikipedia: title or nil}`."
  def entity(id) do
    with {:ok, body} <-
           Client.json("https://www.wikidata.org/wiki/Special:EntityData/#{id}.json", []),
         %{} = entity <- get_in(body, ["entities", id]) do
      photo =
        case get_in(entity, ["claims", "P18"]) do
          [%{"mainsnak" => %{"datavalue" => %{"value" => file}}} | _] when is_binary(file) -> file
          _ -> nil
        end

      {:ok, %{photo: photo, wikipedia: get_in(entity, ["sitelinks", "enwiki", "title"])}}
    else
      {:error, _} = error -> error
      _ -> {:error, :not_found}
    end
  end

  @doc """
  Commons pictures whose file name matches a name, to choose from:
  `[%{file, thumb, page}]`, pictures only (no audio, video or drawings in PDF).
  """
  @spec search(String.t()) :: {:ok, [map()]} | {:error, :unavailable}
  def search(name) do
    params = [
      action: "query",
      generator: "search",
      gsrsearch: "#{name} filetype:bitmap",
      gsrnamespace: 6,
      gsrlimit: 8,
      prop: "imageinfo",
      iiprop: "url|mime",
      iiurlwidth: 240,
      format: "json"
    ]

    case Client.json("https://commons.wikimedia.org/w/api.php", params) do
      {:ok, body} ->
        found =
          for page <- pages(get_in(body, ["query", "pages"])),
              %{"imageinfo" => [info | _]} <- [page],
              info["mime"] in ["image/jpeg", "image/png"],
              is_binary(info["thumburl"]),
              do: %{
                file: String.replace_prefix(page["title"] || "", "File:", ""),
                thumb: info["thumburl"],
                page: info["descriptionurl"]
              }

        {:ok, Enum.reject(found, &(&1.file == ""))}

      {:error, :not_found} ->
        {:ok, []}

      error ->
        error
    end
  end

  @doc "An English Wikipedia page's summary: `%{text, url}`."
  def summary(title) do
    path = title |> String.replace(" ", "_") |> URI.encode(&URI.char_unreserved?/1)

    case Client.json("https://en.wikipedia.org/api/rest_v1/page/summary/#{path}", []) do
      {:ok, %{"type" => "standard", "extract" => text} = body} when text not in [nil, ""] ->
        {:ok, %{text: text, url: get_in(body, ["content_urls", "desktop", "page"])}}

      {:ok, _other} ->
        {:error, :not_found}

      error ->
        error
    end
  end

  @doc """
  A Commons photo, 800 pixels wide: `%{bytes, credit, license, page}`.
  The credit and licence are kept, since most Commons photos ask for them.
  """
  def photo(file) do
    params = [
      action: "query",
      titles: "File:#{file}",
      prop: "imageinfo",
      iiprop: "url|extmetadata",
      iiurlwidth: 800,
      format: "json"
    ]

    with {:ok, body} <- Client.json("https://commons.wikimedia.org/w/api.php", params),
         [%{"imageinfo" => [info | _]} | _] <- body |> get_in(["query", "pages"]) |> pages(),
         url when is_binary(url) <- info["thumburl"] || info["url"],
         {:ok, bytes} <- Client.download(url) do
      meta = info["extmetadata"] || %{}

      {:ok,
       %{
         bytes: bytes,
         credit: meta |> get_in(["Artist", "value"]) |> plain(),
         license: get_in(meta, ["LicenseShortName", "value"]),
         page: info["descriptionurl"]
       }}
    else
      {:error, _} = error -> error
      _ -> {:error, :not_found}
    end
  end

  defp pages(%{} = pages), do: Map.values(pages)
  defp pages(_), do: []

  defp plain(nil), do: nil

  defp plain(html) do
    html
    |> String.replace(~r/<[^>]*>/, "")
    |> String.replace("&amp;", "&")
    |> String.trim()
    |> case do
      "" -> nil
      text -> text
    end
  end
end
