defmodule Cantella.LastFm.Client do
  @moduledoc """
  Last.fm's similar artists (`artist.getSimilar`), by MusicBrainz ID or
  name. Answers are the decoded JSON, or why there isn't one: Last.fm
  refused the key (`:refused`), or it's `:unavailable` for now.
  """

  @version Mix.Project.config()[:version]

  # Last.fm's error codes: an artist it doesn't know, and the ones that
  # mean try later. Any other is a refusal: a bad, suspended, or (from
  # December 2026) non-Pro key.
  @not_found [6]
  @later [8, 11, 16, 29]

  @spec similar(String.t(), keyword) :: {:ok, list} | {:error, :refused | :unavailable}
  def similar(key, artist) do
    params =
      case artist[:mbid] do
        nil -> [artist: artist[:name], autocorrect: 1]
        mbid -> [mbid: mbid]
      end

    [
      base_url: "https://ws.audioscrobbler.com/2.0/",
      params: [method: "artist.getsimilar", api_key: key, format: "json", limit: 50] ++ params,
      headers: [user_agent: "Cantella/#{@version} ( https://github.com/wwdrew/Cantella )"],
      receive_timeout: 15_000
    ]
    |> Keyword.merge(Application.fetch_env!(:cantella, :lastfm)[:req_options])
    |> Req.request()
    |> case do
      {:ok, %Req.Response{body: %{"error" => code}}} when code in @not_found ->
        {:ok, []}

      {:ok, %Req.Response{body: %{"error" => code}}} when code in @later ->
        {:error, :unavailable}

      {:ok, %Req.Response{body: %{"error" => _code}}} ->
        {:error, :refused}

      {:ok, %Req.Response{status: status}} when status in [401, 403] ->
        {:error, :refused}

      {:ok, %Req.Response{status: 200, body: %{"similarartists" => %{"artist" => found}}}} ->
        {:ok, List.wrap(found)}

      {:ok, %Req.Response{}} ->
        {:error, :unavailable}

      {:error, _exception} ->
        {:error, :unavailable}
    end
  end
end
