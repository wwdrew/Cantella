defmodule Cantella.ListenBrainz.Client do
  @moduledoc """
  ListenBrainz's similar artists, worked out from what its listeners play
  in the same sittings. No key is needed. Requests share MusicBrainz's
  pacing, one a second across the MetaBrainz services. Answers are the
  decoded JSON, or `:unavailable` for now.
  """

  alias Cantella.RateLimit

  @version Mix.Project.config()[:version]

  # The listening window and thresholds ListenBrainz's own pages use.
  @algorithm "session_based_days_7500_session_300_contribution_5_threshold_10_limit_100_filter_True_skip_30"

  @spec similar(String.t()) :: {:ok, list} | {:error, :unavailable}
  def similar(mbid) do
    RateLimit.wait(:musicbrainz)

    [
      base_url: "https://labs.api.listenbrainz.org",
      url: "/similar-artists/json",
      params: [artist_mbids: mbid, algorithm: @algorithm],
      headers: [user_agent: "Cantella/#{@version} ( https://github.com/wwdrew/Cantella )"],
      receive_timeout: 15_000
    ]
    |> Keyword.merge(Application.fetch_env!(:cantella, :listenbrainz)[:req_options])
    |> Req.request()
    |> case do
      {:ok, %Req.Response{status: 200, body: body}} when is_list(body) -> {:ok, body}
      # An artist ListenBrainz has no listens for.
      {:ok, %Req.Response{status: status}} when status in [400, 404] -> {:ok, []}
      {:ok, %Req.Response{}} -> {:error, :unavailable}
      {:error, _exception} -> {:error, :unavailable}
    end
  end
end
