defmodule Cantella.MusicBrainz.Client do
  @moduledoc """
  MusicBrainz API requests, paced by `Cantella.RateLimit`. MusicBrainz
  asks every app to name itself and a contact in its User-Agent. Answers
  are the decoded JSON, or why there isn't one: MusicBrainz doesn't have
  it (`:not_found`), or it's `:unavailable` for now (rate limited, down,
  or unreachable).
  """

  alias Cantella.RateLimit

  @version Mix.Project.config()[:version]

  @type error :: :not_found | :unavailable

  @spec get(String.t(), String.t(), keyword) :: {:ok, map} | {:error, error}
  def get(contact, path, params \\ []) do
    RateLimit.wait(:musicbrainz)

    [
      base_url: "https://musicbrainz.org/ws/2",
      url: path,
      params: Keyword.put(params, :fmt, "json"),
      headers: [user_agent: "Cantella/#{@version} ( #{contact} )"],
      receive_timeout: 15_000
    ]
    |> Keyword.merge(Application.fetch_env!(:cantella, :musicbrainz)[:req_options])
    |> Req.request()
    |> case do
      {:ok, %Req.Response{status: 200, body: body}} when is_map(body) -> {:ok, body}
      # An ID MusicBrainz can't read is one it doesn't have.
      {:ok, %Req.Response{status: status}} when status in [400, 404] -> {:error, :not_found}
      {:ok, %Req.Response{}} -> {:error, :unavailable}
      {:error, _exception} -> {:error, :unavailable}
    end
  end
end
