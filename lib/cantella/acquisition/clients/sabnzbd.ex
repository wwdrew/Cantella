defmodule Cantella.Acquisition.Clients.Sabnzbd do
  @moduledoc """
  SABnzbd's API. The .nzb is uploaded rather than its link passed on, as
  Lidarr does; SABnzbd names each job by an nzo_id. A job is in the queue
  while downloading, then in the history while it's checked, repaired,
  unpacked and finished.
  """
  @behaviour Cantella.Acquisition.Client

  alias Cantella.Acquisition.HTTP

  @impl true
  def check(client) do
    with {:ok, %{"version" => version}} <- api(client, mode: "version"),
         {:ok, %{"config" => %{"misc" => misc}}} <-
           api(client, mode: "get_config", section: "misc"),
         {:ok, %{"config" => %{"categories" => categories}}} <-
           api(client, mode: "get_config", section: "categories") do
      complete = misc["complete_dir"]
      category = Enum.find(categories, &(&1["name"] == client.category))

      dir =
        case category do
          %{"dir" => "/" <> _ = dir} -> dir
          %{"dir" => dir} when dir not in [nil, ""] -> Path.join(complete, dir)
          _ -> complete
        end

      problems =
        if category,
          do: [],
          else: [
            "SABnzbd has no “#{client.category}” category, so Cantella's downloads would land with everything else. Add it in SABnzbd's Categories settings."
          ]

      {:ok, %{version: version, download_dir: dir, problems: problems}}
    else
      {:ok, _} -> {:error, "SABnzbd didn't answer as expected"}
      error -> error
    end
  end

  @impl true
  def add(_client, {:magnet, _}, _title), do: {:error, "SABnzbd can't download a torrent"}

  def add(client, {:file, bytes}, title) do
    case request(client,
           method: :post,
           params: [mode: "addfile", cat: client.category, nzbname: title],
           form_multipart: [
             name: {bytes, filename: "#{safe(title)}.nzb", content_type: "application/x-nzb"}
           ]
         ) do
      {:ok, %{"status" => true, "nzo_ids" => [id | _]}} -> {:ok, id}
      {:ok, %{"error" => error}} -> {:error, "SABnzbd: #{error}"}
      {:ok, _} -> {:error, "SABnzbd refused the NZB"}
      error -> error
    end
  end

  defp safe(title), do: String.replace(title, ~r{[/\\:*?"<>|]}, "_")

  @impl true
  def items(client) do
    with {:ok, %{"queue" => %{"slots" => queue}}} <-
           api(client, mode: "queue", category: client.category, limit: 500),
         {:ok, %{"history" => %{"slots" => history}}} <-
           api(client, mode: "history", category: client.category, limit: 500) do
      {:ok, Enum.map(queue, &queued/1) ++ Enum.map(history, &finished/1)}
    else
      {:ok, _} -> {:error, "SABnzbd didn't list its jobs"}
      error -> error
    end
  end

  @impl true
  def remove(client, nzo_id) do
    case api(client, mode: "history", name: "delete", value: nzo_id, del_files: 1) do
      {:ok, _} -> :ok
      error -> error
    end
  end

  defp queued(slot) do
    mb = number(slot["mb"])
    left = number(slot["mbleft"])

    %{
      ref: slot["nzo_id"],
      status:
        case slot["status"] do
          "Paused" -> :paused
          s when s in ["Queued", "Fetching", "Grabbing", "Propagating"] -> :queued
          _ -> :downloading
        end,
      progress: (number(slot["percentage"]) || 0) / 100,
      size: mb && round(mb * 1_048_576),
      size_left: left && round(left * 1_048_576),
      eta_seconds: seconds(slot["timeleft"]),
      client_status: slot["status"],
      path: nil,
      error: nil
    }
  end

  defp finished(slot) do
    {status, error} =
      case slot["status"] do
        "Completed" -> {:completed, nil}
        "Failed" -> {:failed, slot["fail_message"] || "SABnzbd couldn't finish it"}
        # Verifying, repairing, unpacking or moving.
        _ -> {:downloading, nil}
      end

    %{
      ref: slot["nzo_id"],
      status: status,
      progress: if(status == :downloading, do: 0.99, else: 1.0),
      size: slot["bytes"],
      size_left: 0,
      eta_seconds: nil,
      client_status: slot["status"],
      path: if(status == :completed, do: slot["storage"]),
      error: error
    }
  end

  defp number(nil), do: nil
  defp number(n) when is_number(n), do: n

  defp number(s) do
    case Float.parse(to_string(s)) do
      {n, _} -> n
      :error -> nil
    end
  end

  defp seconds(nil), do: nil

  defp seconds(text) do
    case text |> String.split(":") |> Enum.map(&Integer.parse/1) do
      [{h, _}, {m, _}, {s, _}] -> h * 3600 + m * 60 + s
      _ -> nil
    end
  end

  defp api(client, params), do: request(client, params: params)

  defp request(client, options) do
    options =
      options
      |> Keyword.update!(:params, &(&1 ++ [output: "json", apikey: client.api_key]))
      |> Keyword.put(:url, client.url <> "/api")

    case HTTP.request(options) do
      {:ok, %Req.Response{status: 200, body: %{"status" => false, "error" => error}}} ->
        {:error, sab_error(error)}

      {:ok, %Req.Response{status: 200, body: body}} when is_map(body) ->
        {:ok, body}

      {:ok, %Req.Response{status: 200}} ->
        {:error, "SABnzbd didn't answer as expected"}

      {:ok, response} ->
        {:error, "SABnzbd #{HTTP.reason(response)}"}

      {:error, exception} ->
        {:error, "SABnzbd #{HTTP.reason(exception)}"}
    end
  end

  defp sab_error("API Key" <> _), do: "SABnzbd refused the API key"
  defp sab_error(error), do: "SABnzbd: #{error}"
end
