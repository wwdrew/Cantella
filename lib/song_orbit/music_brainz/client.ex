defmodule SongOrbit.MusicBrainz.Client do
  @moduledoc """
  MusicBrainz API requests, one at a time through `Pacer`. MusicBrainz
  asks every app to name itself and a contact in its User-Agent. Answers
  are the decoded JSON, or why there isn't one: MusicBrainz doesn't have
  it (`:not_found`), or it's `:unavailable` for now (rate limited, down,
  or unreachable).
  """

  alias SongOrbit.MusicBrainz.Pacer

  @version Mix.Project.config()[:version]

  @type error :: :not_found | :unavailable

  @spec get(String.t(), String.t(), keyword) :: {:ok, map} | {:error, error}
  def get(contact, path, params \\ []) do
    Pacer.wait()

    [
      base_url: "https://musicbrainz.org/ws/2",
      url: path,
      params: Keyword.put(params, :fmt, "json"),
      headers: [user_agent: "SongOrbit/#{@version} ( #{contact} )"],
      receive_timeout: 15_000
    ]
    |> Keyword.merge(Application.fetch_env!(:song_orbit, :musicbrainz)[:req_options])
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
