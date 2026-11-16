defmodule SongOrbit.AcoustID.Client do
  @moduledoc """
  AcoustID lookups, paced through `Pacer`. Fingerprints are long, so they
  go as a POST form. Answers are the decoded JSON, or why there isn't one:
  the key was `:refused`, or it's `:unavailable` for now (rate limited,
  down, or unreachable).
  """

  alias SongOrbit.AcoustID.Pacer

  @type error :: :refused | :unavailable

  @spec lookup(String.t(), integer, String.t()) :: {:ok, map} | {:error, error}
  def lookup(key, duration, fingerprint) do
    Pacer.wait()

    [
      method: :post,
      url: "https://api.acoustid.org/v2/lookup",
      form: [
        client: key,
        duration: duration,
        fingerprint: fingerprint,
        meta: "recordings releases tracks",
        format: "json"
      ],
      receive_timeout: 15_000
    ]
    |> Keyword.merge(Application.fetch_env!(:song_orbit, :acoustid)[:req_options])
    |> Req.request()
    |> case do
      {:ok, %Req.Response{status: 200, body: %{"status" => "ok"} = body}} ->
        {:ok, body}

      # AcoustID answers a bad key with an error naming it.
      {:ok, %Req.Response{body: %{"status" => "error", "error" => %{"message" => message}}}} ->
        if message =~ ~r/api key|application/i,
          do: {:error, :refused},
          else: {:error, :unavailable}

      {:ok, %Req.Response{}} ->
        {:error, :unavailable}

      {:error, _exception} ->
        {:error, :unavailable}
    end
  end
end
