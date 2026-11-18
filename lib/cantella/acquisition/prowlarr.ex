defmodule Cantella.Acquisition.Prowlarr do
  @moduledoc """
  Prowlarr's API (#119, decision 10): its indexers, and searching each one
  through Prowlarr's own Torznab or Newznab endpoint for it, so answers
  come back in the standard form whichever site they're from.
  """

  alias Cantella.Acquisition.{HTTP, Torznab}

  @doc "Prowlarr's version, as a check that the URL and API key work."
  def version(%{url: url, api_key: key}) do
    case get(url, key, "/api/v1/system/status") do
      {:ok, %{"version" => version}} -> {:ok, version}
      {:ok, _} -> {:error, "didn't answer as Prowlarr does"}
      error -> error
    end
  end

  @doc """
  Prowlarr's indexers: `[%{prowlarr_id, name, protocol, priority, enabled,
  music_search, categories}]`, with Prowlarr's own note on any it has
  disabled for failing.
  """
  def indexers(%{url: url, api_key: key}) do
    with {:ok, indexers} when is_list(indexers) <- get(url, key, "/api/v1/indexer") do
      disabled =
        case get(url, key, "/api/v1/indexerstatus") do
          {:ok, statuses} when is_list(statuses) ->
            Map.new(statuses, &{&1["indexerId"], &1["disabledTill"]})

          _ ->
            %{}
        end

      {:ok,
       for indexer <- indexers do
         caps = indexer["capabilities"] || %{}
         params = caps["musicSearchParams"] || []

         %{
           prowlarr_id: indexer["id"],
           name: indexer["name"],
           protocol: indexer["protocol"],
           priority: indexer["priority"] || 25,
           enabled: indexer["enable"] != false,
           music_search: "artist" in params and "album" in params,
           categories: categories(caps["categories"] || []),
           disabled_till: disabled[indexer["id"]]
         }
       end}
    else
      {:ok, _} -> {:error, "didn't answer as Prowlarr does"}
      error -> error
    end
  end

  defp categories(categories) do
    Enum.flat_map(categories, fn category ->
      [category["id"] | Enum.map(category["subCategories"] || [], & &1["id"])]
    end)
    |> Enum.filter(&is_integer/1)
  end

  @doc """
  Searches one indexer for an album (`%{artist, album}`) or words
  (`%{query}`), or reads its feed (`:feed`): `{:ok, [Result]}` or
  `{:error, message}`.
  """
  def search(%{url: url, api_key: key}, indexer, terms),
    do: Torznab.search("#{url}/#{indexer.prowlarr_id}/api", key, indexer, terms)

  @doc """
  Fetches a result's download, which Prowlarr's links carry their own key
  for: `{:ok, {:file, bytes}}` (a .torrent or .nzb), `{:ok, {:magnet,
  uri}}`, or `{:error, message}`. Redirects are followed by hand, since
  one may lead to a magnet link.
  """
  def fetch(download_url, hops \\ 3)

  def fetch("magnet:" <> _ = magnet, _hops), do: {:ok, {:magnet, magnet}}
  def fetch(_url, 0), do: {:error, "redirected too many times"}

  def fetch(download_url, hops) do
    case HTTP.request(
           url: download_url,
           redirect: false,
           decode_body: false,
           receive_timeout: 60_000
         ) do
      {:ok, %Req.Response{status: 200, body: body}} when byte_size(body) > 0 ->
        {:ok, {:file, body}}

      {:ok, %Req.Response{status: status} = response} when status in 300..399 ->
        case Req.Response.get_header(response, "location") do
          [location | _] -> fetch(URI.merge(download_url, location) |> to_string(), hops - 1)
          [] -> {:error, HTTP.reason(response)}
        end

      {:ok, response} ->
        {:error, HTTP.reason(response)}

      {:error, exception} ->
        {:error, HTTP.reason(exception)}
    end
  end

  defp get(url, key, path) do
    case HTTP.request(url: url <> path, headers: [x_api_key: key]) do
      {:ok, %Req.Response{status: 200, body: body}} -> {:ok, body}
      {:ok, %Req.Response{status: 401}} -> {:error, "refused the API key"}
      {:ok, response} -> {:error, HTTP.reason(response)}
      {:error, exception} -> {:error, HTTP.reason(exception)}
    end
  end
end
