defmodule Cantella.Discogs.Client do
  @moduledoc """
  Discogs API requests, paced by `Cantella.RateLimit`. Answers are the
  decoded JSON, or why there isn't one: the token was `:refused`, Discogs
  doesn't have it (`:not_found`), or it's `:unavailable` for now (rate
  limited, down, or unreachable). With `private: true`, a 403 means the
  User's collection or wantlist is `:private`, not that the token was refused.
  """

  alias Cantella.RateLimit

  @user_agent "Cantella/#{Mix.Project.config()[:version]} +https://github.com/wwdrew/Cantella"

  @type error :: :refused | :not_found | :unavailable | :private

  @spec get(String.t(), String.t(), keyword, keyword) :: {:ok, map} | {:error, error}
  def get(token, path, params \\ [], opts \\ []) do
    RateLimit.wait(:discogs)
    private = opts[:private] == true

    [
      base_url: "https://api.discogs.com",
      url: path,
      params: params,
      headers: [
        user_agent: @user_agent,
        authorization: "Discogs token=#{token}"
      ],
      receive_timeout: 15_000
    ]
    |> Keyword.merge(Application.fetch_env!(:cantella, :discogs)[:req_options])
    |> Req.request()
    |> case do
      {:ok, %Req.Response{status: 200, body: body}} when is_map(body) -> {:ok, body}
      {:ok, %Req.Response{status: 403}} when private -> {:error, :private}
      {:ok, %Req.Response{status: status}} when status in [401, 403] -> {:error, :refused}
      {:ok, %Req.Response{status: 404}} -> {:error, :not_found}
      {:ok, %Req.Response{}} -> {:error, :unavailable}
      {:error, _exception} -> {:error, :unavailable}
    end
  end
end
