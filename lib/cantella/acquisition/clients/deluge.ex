defmodule Cantella.Acquisition.Clients.Deluge do
  @moduledoc """
  Deluge through its Web UI's JSON API (#125), as Lidarr connects: with
  the Web UI's password, then to its first daemon when it isn't already.
  The category is a Deluge label (decision 3), from Deluge's Label
  plugin: created when missing, and only torrents carrying it are
  followed. A .torrent file is uploaded rather than its link passed on,
  as with qBittorrent; either way the torrent is known by its info hash.
  """
  @behaviour Cantella.Acquisition.Client

  alias Cantella.Acquisition.{HTTP, Torrent}

  @fields ~w(hash name state progress eta message is_finished save_path total_size total_done
             ratio stop_at_ratio stop_ratio is_auto_managed)

  @impl true
  def check(client) do
    with {:ok, cookie} <- connect(client),
         {:ok, version} <- call(client, cookie, "daemon.info"),
         {:ok, config} <- call(client, cookie, "core.get_config"),
         {:ok, plugins} <- call(client, cookie, "core.get_enabled_plugins") do
      problems =
        if "Label" in plugins,
          do: [],
          else: [
            "Deluge's Label plugin is off, so Cantella can't keep its torrents apart: turn it on in Deluge's Preferences → Plugins."
          ]

      {:ok,
       %{
         version: to_string(version),
         download_dir: config["download_location"],
         problems: problems
       }}
    end
  end

  @impl true
  def add(client, download, _title) do
    with {:ok, hash, method, params} <- payload(download),
         {:ok, cookie} <- connect(client),
         :ok <- ensure_label(client, cookie),
         {:ok, added} <- call(client, cookie, method, params),
         hash = if(is_binary(added), do: String.downcase(added), else: hash),
         {:ok, _} <- call(client, cookie, "label.set_torrent", [hash, label(client)]) do
      {:ok, hash}
    end
  end

  defp payload({:file, bytes}) do
    case Torrent.info_hash(bytes) do
      {:ok, hash} ->
        {:ok, hash, "core.add_torrent_file", ["#{hash}.torrent", Base.encode64(bytes), %{}]}

      :error ->
        {:error, "the indexer's download isn't a torrent file"}
    end
  end

  defp payload({:magnet, uri}) do
    case Torrent.magnet_hash(uri) do
      {:ok, hash} -> {:ok, hash, "core.add_torrent_magnet", [uri, %{}]}
      :error -> {:error, "the magnet link doesn't name a torrent"}
    end
  end

  # Deluge's labels are lowercase.
  defp label(client), do: String.downcase(client.category)

  defp ensure_label(client, cookie) do
    case call(client, cookie, "label.get_labels") do
      {:ok, labels} when is_list(labels) ->
        if label(client) in labels do
          :ok
        else
          with {:ok, _} <- call(client, cookie, "label.add", [label(client)]), do: :ok
        end

      {:error, _} ->
        {:error, "Deluge's Label plugin is off: turn it on in Deluge's Preferences → Plugins"}
    end
  end

  @impl true
  def items(client) do
    with {:ok, cookie} <- connect(client),
         {:ok, torrents} when is_map(torrents) <-
           call(client, cookie, "core.get_torrents_status", [%{"label" => label(client)}, @fields]) do
      {:ok, torrents |> Map.values() |> Enum.map(&item/1)}
    else
      {:ok, _} -> {:error, "Deluge didn't list its torrents"}
      error -> error
    end
  end

  @impl true
  def remove(client, hash) do
    with {:ok, cookie} <- connect(client),
         {:ok, _} <- call(client, cookie, "core.remove_torrent", [hash, true]),
         do: :ok
  end

  @doc false
  def item(t) do
    state = t["state"]
    progress = (t["progress"] || 0) / 100
    done = progress >= 1.0 or state == "Seeding"
    eta = t["eta"]

    status =
      cond do
        state == "Error" -> :failed
        done -> :completed
        state == "Paused" -> :paused
        state in ~w(Queued Checking Allocating Moving) -> :queued
        true -> :downloading
      end

    %{
      ref: String.downcase(t["hash"]),
      status: status,
      progress: if(done, do: 1.0, else: progress * 1.0),
      size: t["total_size"],
      size_left: if(t["total_size"], do: max(t["total_size"] - (t["total_done"] || 0), 0)),
      eta_seconds: if(is_number(eta) and eta > 0, do: round(eta)),
      client_status: state,
      path: if(t["save_path"] && t["name"], do: Path.join(t["save_path"], t["name"])),
      error: if(status == :failed, do: "Deluge: #{t["message"]}"),
      # As Lidarr reads it: paused by Deluge once its stop ratio is reached.
      seeding_done:
        done and state == "Paused" and t["is_auto_managed"] == true and
          t["stop_at_ratio"] == true and is_number(t["ratio"]) and
          t["ratio"] >= (t["stop_ratio"] || 0)
    }
  end

  # Logs in to the Web UI, then connects it to its first daemon when it
  # isn't connected to one: the session cookie, or why not.
  defp connect(client) do
    with {:ok, cookie} <- login(client),
         {:ok, connected} <- call(client, cookie, "web.connected") do
      if connected do
        {:ok, cookie}
      else
        case call(client, cookie, "web.get_hosts") do
          {:ok, [[host_id | _] | _]} ->
            with {:ok, _} <- call(client, cookie, "web.connect", [host_id]), do: {:ok, cookie}

          {:ok, _} ->
            {:error, "Deluge's Web UI has no daemon to connect to"}

          error ->
            error
        end
      end
    end
  end

  defp login(client) do
    case request(client, nil, "auth.login", [client.password || ""]) do
      {:ok, %Req.Response{status: 200, body: %{"result" => true}} = response} ->
        cookie =
          response
          |> Req.Response.get_header("set-cookie")
          |> Enum.find_value(fn header ->
            case Regex.run(~r/\b_session_id=([^;]+)/, header) do
              [_, value] -> "_session_id=#{value}"
              nil -> nil
            end
          end)

        if cookie, do: {:ok, cookie}, else: {:error, "Deluge didn't start a session"}

      {:ok, %Req.Response{status: 200}} ->
        {:error, "Deluge refused the password"}

      {:ok, response} ->
        {:error, "Deluge #{HTTP.reason(response)}"}

      {:error, exception} ->
        {:error, "Deluge #{HTTP.reason(exception)}"}
    end
  end

  @doc "One call to Deluge's Web UI: `{:ok, result}` or `{:error, message}`."
  def call(client, cookie, method, params \\ []) do
    case request(client, cookie, method, params) do
      {:ok, %Req.Response{status: 200, body: %{"error" => nil} = body}} ->
        {:ok, body["result"]}

      {:ok, %Req.Response{status: 200, body: %{"error" => %{"message" => message}}}} ->
        {:error, "Deluge: #{message}"}

      {:ok, response} ->
        {:error, "Deluge #{HTTP.reason(response)}"}

      {:error, exception} ->
        {:error, "Deluge #{HTTP.reason(exception)}"}
    end
  end

  defp request(client, cookie, method, params) do
    HTTP.request(
      method: :post,
      url: client.url <> "/json",
      json: %{"method" => method, "params" => params, "id" => System.unique_integer([:positive])},
      headers: if(cookie, do: [cookie: cookie], else: [])
    )
  end
end
