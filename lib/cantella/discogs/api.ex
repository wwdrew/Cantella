defmodule Cantella.Discogs.API do
  @moduledoc false
  # Discogs HTTP via Client, with connection status recording.

  alias Cantella.Settings
  alias Cantella.Discogs.Client

  @doc false
  def get(path, params \\ [], opts \\ []), do: request(path, params, opts)

  # Same source as Connection.token/0: DISCOGS_TOKEN via Application env.
  # (Not Settings — that key is never written.)
  defp token do
    case Application.get_env(:cantella, :discogs_token) do
      token when is_binary(token) and token != "" -> token
      _ -> nil
    end
  end

  # A refusal is retried at most every five minutes, without asking Discogs
  # in between.
  defp request(path, params, opts) do
    status = Settings.get("discogs_status", %{})
    checked = datetime(status["checked_at"])

    if (status["refused"] == true and checked) &&
         DateTime.diff(DateTime.utc_now(), checked) < 300 do
      {:error, :refused}
    else
      # Many releases share an artist: one request answers them all.
      Cantella.RequestCache.fetch(
        {:discogs, path, Enum.sort(params), opts[:private] == true},
        fn ->
          result = Client.get(token(), path, params, opts)
          record(result)
          result
        end
      )
    end
  end

  defp record(result) do
    now = DateTime.to_iso8601(DateTime.utc_now())
    before = Settings.get("discogs_status", %{})

    changes =
      case result do
        {:error, :refused} ->
          %{"refused" => true, "failing_since" => before["failing_since"] || now}

        {:error, :unavailable} ->
          %{"failing_since" => before["failing_since"] || now}

        _answered ->
          %{"refused" => false, "failing_since" => nil, "last_ok_at" => now}
      end

    update_status(Map.put(changes, "checked_at", now))

    if Map.take(before, ["refused", "failing_since"]) !=
         Map.take(Settings.get("discogs_status"), ["refused", "failing_since"]) do
      Cantella.Events.broadcast("discogs", {:discogs, :changed})
      Cantella.Artwork.queue_sources_due()
    end
  end

  @doc false
  def update_status(changes),
    do: Settings.put("discogs_status", Map.merge(Settings.get("discogs_status", %{}), changes))

  @doc false
  def datetime(nil), do: nil

  def datetime(iso) do
    {:ok, dt, _} = DateTime.from_iso8601(iso)
    dt
  end
end
