defmodule Cantella.Acquisition.Clients.QBittorrent do
  @moduledoc """
  qBittorrent's Web API (v2). A .torrent file is uploaded rather than its
  link passed on, as Lidarr does, so qBittorrent needn't reach Prowlarr;
  either way the torrent is known by its info hash.
  """
  @behaviour Cantella.Acquisition.Client

  alias Cantella.Acquisition.{HTTP, Torrent}

  @impl true
  def check(client) do
    with {:ok, cookie} <- login(client),
         {:ok, version} <- get(client, cookie, "/api/v2/app/version"),
         {:ok, prefs} <- get(client, cookie, "/api/v2/app/preferences"),
         {:ok, categories} <- get(client, cookie, "/api/v2/torrents/categories") do
      category = is_map(categories) && categories[client.category]
      save_path = prefs["save_path"]

      dir =
        case category do
          %{"savePath" => "/" <> _ = path} -> path
          %{"savePath" => path} when path not in [nil, ""] -> Path.join(save_path, path)
          _ -> save_path
        end

      {:ok, %{version: String.trim(to_string(version)), download_dir: dir, problems: []}}
    end
  end

  @impl true
  def add(client, download, _title) do
    with {:ok, cookie} <- login(client),
         {:ok, hash, fields} <- payload(download),
         {:ok, %Req.Response{status: 200, body: body}} <-
           request(client, cookie,
             method: :post,
             url: "/api/v2/torrents/add",
             form_multipart: fields ++ [category: client.category]
           ) do
      cond do
        added?(body) -> {:ok, hash}
        # Already there, from an earlier try: it's the one to watch.
        present?(client, cookie, hash) -> {:ok, hash}
        true -> {:error, "refused the torrent (it may be there already)"}
      end
    else
      {:ok, response} -> {:error, "qBittorrent #{HTTP.reason(response)}"}
      {:error, %{} = exception} -> {:error, "qBittorrent #{HTTP.reason(exception)}"}
      error -> error
    end
  end

  defp present?(client, cookie, hash) do
    match?(
      {:ok, [_ | _]},
      get(client, cookie, "/api/v2/torrents/info", hashes: hash)
    )
  end

  @doc false
  # Older qBittorrent answers "Ok." or "Fails."; v5 answers with counts,
  # such as `%{"success_count" => 1, "pending_count" => 0, "failure_count" => 0}`
  # (a magnet link still fetching its metadata is pending).
  def added?(%{"success_count" => success, "pending_count" => pending}),
    do: success + pending > 0

  def added?(%{"success_count" => success}), do: success > 0
  def added?(body) when is_binary(body), do: String.trim(body) != "Fails."
  def added?(_body), do: true

  defp payload({:file, bytes}) do
    case Torrent.info_hash(bytes) do
      {:ok, hash} ->
        {:ok, hash,
         [
           torrents:
             {bytes, filename: "#{hash}.torrent", content_type: "application/x-bittorrent"}
         ]}

      :error ->
        {:error, "the indexer's download isn't a torrent file"}
    end
  end

  defp payload({:magnet, uri}) do
    case Torrent.magnet_hash(uri) do
      {:ok, hash} -> {:ok, hash, [urls: uri]}
      :error -> {:error, "the magnet link doesn't name a torrent"}
    end
  end

  @impl true
  def items(client) do
    with {:ok, cookie} <- login(client),
         {:ok, torrents} when is_list(torrents) <-
           get(client, cookie, "/api/v2/torrents/info", category: client.category) do
      {:ok, Enum.map(torrents, &item/1)}
    else
      {:ok, _} -> {:error, "qBittorrent didn't list its torrents"}
      error -> error
    end
  end

  @impl true
  def remove(client, hash) do
    with {:ok, cookie} <- login(client),
         {:ok, %Req.Response{status: 200}} <-
           request(client, cookie,
             method: :post,
             url: "/api/v2/torrents/delete",
             form: [hashes: hash, deleteFiles: true]
           ) do
      :ok
    else
      {:ok, response} -> {:error, "qBittorrent #{HTTP.reason(response)}"}
      {:error, %{} = exception} -> {:error, "qBittorrent #{HTTP.reason(exception)}"}
      error -> error
    end
  end

  # https://github.com/qbittorrent/qBittorrent/wiki/WebUI-API-(qBittorrent-4.1)#get-torrent-list
  defp item(t) do
    state = t["state"]
    progress = t["progress"] || 0.0

    status =
      cond do
        state in ~w(error missingFiles) -> :failed
        progress >= 1.0 -> :completed
        state in ~w(pausedDL stoppedDL) -> :paused
        state in ~w(queuedDL) -> :queued
        true -> :downloading
      end

    eta = t["eta"]

    %{
      ref: String.downcase(t["hash"]),
      status: status,
      progress: progress * 1.0,
      size: t["size"] || t["total_size"],
      size_left: t["amount_left"],
      # qBittorrent's "forever" is 8640000.
      eta_seconds: if(is_integer(eta) and eta < 8_640_000, do: eta),
      client_status: state,
      path: t["content_path"] || t["save_path"],
      error: if(status == :failed, do: state_error(state)),
      seeding_done: state in ~w(pausedUP stoppedUP)
    }
  end

  defp state_error("missingFiles"), do: "qBittorrent can't find its files"
  defp state_error(_), do: "qBittorrent reports an error"

  # A blank username is qBittorrent's "bypass authentication" for this host.
  defp login(%{username: user}) when user in [nil, ""], do: {:ok, nil}

  defp login(client) do
    case HTTP.request(
           method: :post,
           url: client.url <> "/api/v2/auth/login",
           form: [username: client.username, password: client.password || ""],
           headers: [referer: client.url]
         ) do
      {:ok, %Req.Response{status: 200} = response} ->
        cookie =
          response
          |> Req.Response.get_header("set-cookie")
          |> Enum.find_value(fn header ->
            case Regex.run(~r/\b(SID|QBT_SID_\w+)=([^;]+)/, header) do
              [_, name, value] -> "#{name}=#{value}"
              nil -> nil
            end
          end)

        if cookie,
          do: {:ok, cookie},
          else: {:error, "qBittorrent refused the username or password"}

      {:ok, %Req.Response{status: 403}} ->
        {:error, "qBittorrent has banned this address after failed logins"}

      {:ok, response} ->
        {:error, "qBittorrent #{HTTP.reason(response)}"}

      {:error, exception} ->
        {:error, "qBittorrent #{HTTP.reason(exception)}"}
    end
  end

  defp get(client, cookie, path, params \\ []) do
    case request(client, cookie, url: path, params: params) do
      {:ok, %Req.Response{status: 200, body: body}} -> {:ok, body}
      {:ok, %Req.Response{status: 403}} -> {:error, "qBittorrent refused the login"}
      {:ok, response} -> {:error, "qBittorrent #{HTTP.reason(response)}"}
      {:error, exception} -> {:error, "qBittorrent #{HTTP.reason(exception)}"}
    end
  end

  defp request(client, cookie, options) do
    headers = [referer: client.url] ++ if(cookie, do: [cookie: cookie], else: [])

    options
    |> Keyword.update!(:url, &(client.url <> &1))
    |> Keyword.put(:headers, headers)
    |> HTTP.request()
  end
end
