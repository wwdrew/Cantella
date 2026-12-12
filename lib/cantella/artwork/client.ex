defmodule Cantella.Artwork.Client do
  @moduledoc """
  Cover Art Archive lookups and image downloads. Cover Art Archive requests
  share MusicBrainz's pacing, as its sister service. Answers are the
  decoded JSON or the image's bytes, or why there isn't one: `:not_found`,
  or `:unavailable` for now.
  """

  @version Mix.Project.config()[:version]

  @doc """
  The Cover Art Archive's images for a MusicBrainz release, or for a
  release group (`:release_group`: those of the release it shows for the album).
  """
  def cover_art(mbid, kind \\ :release) do
    Cantella.RateLimit.wait(:musicbrainz)
    path = if kind == :release_group, do: "release-group", else: "release"

    "https://coverartarchive.org/#{path}/#{mbid}" |> request() |> decoded()
  end

  @doc "A JSON answer from an image source other than the Cover Art Archive (Apple's search)."
  def json(url, params), do: url |> request(params: params) |> decoded()

  # An answer that isn't JSON is the service having trouble.
  defp decoded({:ok, body}) when is_map(body), do: {:ok, body}

  defp decoded({:ok, body}) when is_binary(body) do
    case JSON.decode(body) do
      {:ok, decoded} -> {:ok, decoded}
      {:error, _} -> {:error, :unavailable}
    end
  end

  defp decoded(error), do: error

  @doc "An image's bytes."
  def download(url) do
    case request(url) do
      {:ok, image} when is_binary(image) and image != "" -> {:ok, image}
      {:ok, _} -> {:error, :unavailable}
      error -> error
    end
  end

  defp request(url, opts \\ []) do
    contact = Cantella.MusicBrainz.contact() || "no contact"

    [
      url: url,
      params: Keyword.get(opts, :params, []),
      headers: [user_agent: "Cantella/#{@version} ( #{contact} )"],
      decode_body: false,
      receive_timeout: 30_000
    ]
    |> Keyword.merge(Application.get_env(:cantella, :artwork, [])[:req_options] || [])
    |> Cantella.PublicFetch.request()
    |> case do
      {:ok, %Req.Response{status: 200, body: body}} -> {:ok, body}
      {:ok, %Req.Response{status: status}} when status in [400, 404] -> {:error, :not_found}
      {:ok, %Req.Response{}} -> {:error, :unavailable}
      {:error, _reason} -> {:error, :unavailable}
    end
  end
end
