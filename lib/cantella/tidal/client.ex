defmodule Cantella.Tidal.Client do
  @moduledoc """
  TIDAL's developer API (v2, JSON:API), as an app with no user signed in:
  an access token from the client-credentials flow, kept until it's near
  its expiry. Answers are the decoded JSON, or why there isn't one: TIDAL
  refused the credentials (`:refused`), doesn't have it (`:not_found`),
  or it's `:unavailable` for now.
  """

  @version Mix.Project.config()[:version]
  @token_key {__MODULE__, :token}

  @spec get({String.t(), String.t()}, String.t(), keyword) ::
          {:ok, map} | {:error, :refused | :not_found | :unavailable}
  def get(credentials, path, params) do
    with {:ok, token} <- token(credentials) do
      [
        base_url: "https://openapi.tidal.com/v2",
        url: path,
        params: params,
        auth: {:bearer, token},
        headers: [
          accept: "application/vnd.api+json",
          user_agent: "Cantella/#{@version} ( https://github.com/wwdrew/Cantella )"
        ],
        receive_timeout: 15_000
      ]
      |> request()
      |> case do
        {:ok, %Req.Response{status: 200, body: body}} when is_map(body) ->
          {:ok, body}

        {:ok, %Req.Response{status: 401}} ->
          :persistent_term.erase(@token_key)
          {:error, :refused}

        {:ok, %Req.Response{status: status}} when status in [400, 404] ->
          {:error, :not_found}

        _other ->
          {:error, :unavailable}
      end
    end
  end

  defp token({id, secret} = credentials) do
    now = System.system_time(:second)

    case :persistent_term.get(@token_key, nil) do
      {^credentials, token, expires} when expires > now + 60 ->
        {:ok, token}

      _ ->
        [
          url: "https://auth.tidal.com/v1/oauth2/token",
          method: :post,
          form: [grant_type: "client_credentials"],
          auth: {:basic, "#{id}:#{secret}"},
          receive_timeout: 15_000
        ]
        |> request()
        |> case do
          {:ok, %Req.Response{status: 200, body: %{"access_token" => token} = body}} ->
            :persistent_term.put(
              @token_key,
              {credentials, token, now + (body["expires_in"] || 3600)}
            )

            {:ok, token}

          {:ok, %Req.Response{status: status}} when status in [400, 401, 403] ->
            {:error, :refused}

          _other ->
            {:error, :unavailable}
        end
    end
  end

  defp request(options),
    do:
      options
      |> Keyword.merge(Application.fetch_env!(:cantella, :tidal)[:req_options])
      |> Req.request()
end
