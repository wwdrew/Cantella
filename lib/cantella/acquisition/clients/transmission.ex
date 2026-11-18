defmodule Cantella.Acquisition.Clients.Transmission do
  @moduledoc """
  Transmission's RPC (#125). Transmission has no categories, so, as
  Lidarr does, the category is a folder inside Transmission's download
  folder: every torrent Cantella adds is saved there, and only torrents
  saved there are followed (decision 2). A .torrent file is uploaded
  rather than its link passed on, as with qBittorrent; either way the
  torrent is known by its info hash.

  The address is Transmission's web interface; the RPC is at
  `/transmission/rpc` under it, unless the address already ends in
  `/rpc`.
  """
  @behaviour Cantella.Acquisition.Client

  alias Cantella.Acquisition.{HTTP, Torrent}

  @fields ~w(hashString name downloadDir status percentDone totalSize sizeWhenDone
             leftUntilDone eta error errorString isFinished)

  @impl true
  def check(client) do
    with {:ok, session} <- call(client, "session-get") do
      {:ok,
       %{
         version: session["version"] |> to_string() |> String.split(" ") |> hd(),
         download_dir: dir(client, session),
         problems: []
       }}
    end
  end

  # The category's folder inside Transmission's download folder.
  defp dir(client, session), do: Path.join(session["download-dir"], client.category)

  @impl true
  def add(client, download, _title) do
    with {:ok, hash, arguments} <- payload(download),
         {:ok, session} <- call(client, "session-get"),
         {:ok, added} <-
           call(
             client,
             "torrent-add",
             Map.put(arguments, "download-dir", dir(client, session))
           ) do
      case added["torrent-added"] || added["torrent-duplicate"] do
        %{"hashString" => added_hash} -> {:ok, String.downcase(added_hash)}
        _ -> {:ok, hash}
      end
    end
  end

  defp payload({:file, bytes}) do
    case Torrent.info_hash(bytes) do
      {:ok, hash} -> {:ok, hash, %{"metainfo" => Base.encode64(bytes)}}
      :error -> {:error, "the indexer's download isn't a torrent file"}
    end
  end

  defp payload({:magnet, uri}) do
    case Torrent.magnet_hash(uri) do
      {:ok, hash} -> {:ok, hash, %{"filename" => uri}}
      :error -> {:error, "the magnet link doesn't name a torrent"}
    end
  end

  @impl true
  def items(client) do
    with {:ok, session} <- call(client, "session-get"),
         {:ok, %{"torrents" => torrents}} when is_list(torrents) <-
           call(client, "torrent-get", %{"fields" => @fields}) do
      dir = trim(dir(client, session))

      {:ok,
       torrents
       |> Enum.filter(&(trim(&1["downloadDir"]) == dir))
       |> Enum.map(&item/1)}
    else
      {:ok, _} -> {:error, "Transmission didn't list its torrents"}
      error -> error
    end
  end

  defp trim(path), do: String.trim_trailing(to_string(path), "/")

  @impl true
  def remove(client, hash) do
    with {:ok, _} <-
           call(client, "torrent-remove", %{"ids" => [hash], "delete-local-data" => true}),
         do: :ok
  end

  # https://github.com/transmission/transmission/blob/main/docs/rpc-spec.md#33-torrent-accessor-torrent-get
  @statuses %{
    0 => "stopped",
    1 => "check pending",
    2 => "checking",
    3 => "download pending",
    4 => "downloading",
    5 => "seed pending",
    6 => "seeding"
  }

  @doc false
  def item(t) do
    state = t["status"]
    progress = (t["percentDone"] || 0) * 1.0
    done = progress >= 1.0 or t["leftUntilDone"] == 0
    eta = t["eta"]

    status =
      cond do
        # 3 is a local error, such as a full disk; tracker errors pass.
        t["error"] == 3 -> :failed
        done -> :completed
        state == 0 -> :paused
        state in [1, 2, 3] -> :queued
        true -> :downloading
      end

    %{
      ref: String.downcase(t["hashString"]),
      status: status,
      progress: if(done, do: 1.0, else: progress),
      size: t["sizeWhenDone"] || t["totalSize"],
      size_left: t["leftUntilDone"],
      # -1 is "not available", -2 "unknown".
      eta_seconds: if(is_integer(eta) and eta >= 0, do: eta),
      client_status: Map.get(@statuses, state, "unknown"),
      path: if(t["downloadDir"] && t["name"], do: Path.join(t["downloadDir"], t["name"])),
      error: if(status == :failed, do: "Transmission: #{t["errorString"]}"),
      # Stopped by Transmission once its seeding goal (ratio or idle time) is reached.
      seeding_done: done and state == 0 and t["isFinished"] == true
    }
  end

  @doc """
  One RPC call: `{:ok, arguments}` or `{:error, message}`. Transmission
  answers a call without its session id with 409 and the id to use, so
  that's asked for first.
  """
  def call(client, method, arguments \\ %{}) do
    with {:ok, session_id} <- session_id(client) do
      case request(client, session_id, method, arguments) do
        {:ok, %Req.Response{status: 200, body: %{"result" => "success"} = body}} ->
          {:ok, body["arguments"] || %{}}

        {:ok, %Req.Response{status: 200, body: %{"result" => result}}} ->
          {:error, "Transmission: #{result}"}

        {:ok, %Req.Response{status: 401}} ->
          {:error, "Transmission refused the username or password"}

        {:ok, %Req.Response{status: 403}} ->
          {:error, "Transmission refused this address: add it to its RPC whitelist"}

        {:ok, response} ->
          {:error, "Transmission #{HTTP.reason(response)}"}

        {:error, exception} ->
          {:error, "Transmission #{HTTP.reason(exception)}"}
      end
    end
  end

  defp session_id(client) do
    case request(client, nil, "session-get", %{"fields" => ["version"]}) do
      {:ok, %Req.Response{status: 409} = response} ->
        case Req.Response.get_header(response, "x-transmission-session-id") do
          [id | _] -> {:ok, id}
          [] -> {:error, "Transmission didn't give a session id"}
        end

      {:ok, %Req.Response{status: 200}} ->
        {:ok, nil}

      {:ok, %Req.Response{status: 401}} ->
        {:error, "Transmission refused the username or password"}

      {:ok, %Req.Response{status: 403}} ->
        {:error, "Transmission refused this address: add it to its RPC whitelist"}

      {:ok, response} ->
        {:error, "Transmission #{HTTP.reason(response)}"}

      {:error, exception} ->
        {:error, "Transmission #{HTTP.reason(exception)}"}
    end
  end

  defp request(client, session_id, method, arguments) do
    headers = if session_id, do: ["x-transmission-session-id": session_id], else: []

    [
      method: :post,
      url: rpc_url(client.url),
      json: %{"method" => method, "arguments" => arguments},
      headers: headers
    ]
    |> then(fn options ->
      if client.username in [nil, ""],
        do: options,
        else: Keyword.put(options, :auth, {:basic, "#{client.username}:#{client.password}"})
    end)
    |> HTTP.request()
  end

  defp rpc_url(url) do
    if String.ends_with?(url, "/rpc"), do: url, else: url <> "/transmission/rpc"
  end
end
