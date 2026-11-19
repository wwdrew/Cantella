defmodule Cantella.AppleMusic.Client do
  @moduledoc """
  The Apple Music API's catalogue, with a developer token. Answers are
  the decoded JSON, or why there isn't one: Apple refused the token
  (`:refused`), doesn't have it (`:not_found`), or it's `:unavailable`
  for now (rate limited, down, or unreachable).
  """

  alias Cantella.AppleMusic.Token

  @version Mix.Project.config()[:version]

  def get(credentials, path, params) do
    with {:ok, token} <- Token.get(credentials) do
      [
        base_url: "https://api.music.apple.com/v1",
        url: path,
        params: params,
        auth: {:bearer, token},
        headers: [user_agent: "Cantella/#{@version} ( https://github.com/wwdrew/Cantella )"],
        receive_timeout: 15_000
      ]
      |> Keyword.merge(Application.fetch_env!(:cantella, :apple_music)[:req_options])
      |> Req.request()
      |> case do
        {:ok, %Req.Response{status: 200, body: body}} when is_map(body) ->
          {:ok, body}

        {:ok, %Req.Response{status: status}} when status in [401, 403] ->
          Token.forget()
          {:error, :refused}

        {:ok, %Req.Response{status: status}} when status in [400, 404] ->
          {:error, :not_found}

        _other ->
          {:error, :unavailable}
      end
    end
  end
end
