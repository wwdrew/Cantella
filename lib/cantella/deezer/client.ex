defmodule Cantella.Deezer.Client do
  @moduledoc """
  Deezer's public API: no key. Answers are the decoded JSON, or
  `:unavailable` for now (over its quota, down, or unreachable).
  """

  @version Mix.Project.config()[:version]

  @spec get(String.t(), keyword) :: {:ok, map} | {:error, :not_found | :unavailable}
  def get(path, params \\ []) do
    [
      base_url: "https://api.deezer.com",
      url: path,
      params: params,
      headers: [user_agent: "Cantella/#{@version} ( https://github.com/wwdrew/Cantella )"],
      receive_timeout: 15_000
    ]
    |> Keyword.merge(Application.fetch_env!(:cantella, :deezer)[:req_options])
    |> Req.request()
    |> case do
      # Deezer answers 200 with an error inside: 800 is "no data".
      {:ok, %Req.Response{status: 200, body: %{"error" => %{"code" => 800}}}} ->
        {:error, :not_found}

      {:ok, %Req.Response{status: 200, body: %{"error" => _}}} ->
        {:error, :unavailable}

      {:ok, %Req.Response{status: 200, body: body}} when is_map(body) ->
        {:ok, body}

      {:ok, %Req.Response{status: 404}} ->
        {:error, :not_found}

      {:ok, %Req.Response{}} ->
        {:error, :unavailable}

      {:error, _exception} ->
        {:error, :unavailable}
    end
  end
end
