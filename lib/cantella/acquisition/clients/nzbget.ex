defmodule Cantella.Acquisition.Clients.NZBGet do
  @moduledoc """
  NZBGet's JSON-RPC (#125), with its control username and password, as
  Lidarr connects. The .nzb is uploaded rather than its link passed on,
  under Cantella's category; NZBGet names each job by an NZBID. A job is
  in the queue while it downloads and is post-processed, then in the
  history once it's finished or failed.
  """
  @behaviour Cantella.Acquisition.Client

  alias Cantella.Acquisition.HTTP

  @impl true
  def check(client) do
    with {:ok, version} <- call(client, "version"),
         {:ok, config} when is_list(config) <- call(client, "config") do
      config = Map.new(config, &{&1["Name"], &1["Value"]})

      category =
        Enum.find_value(config, fn {name, value} ->
          with [_, n] <- Regex.run(~r/^Category(\d+)\.Name$/, name),
               true <- String.downcase(value) == String.downcase(client.category),
               do: n,
               else: (_ -> nil)
        end)

      dir =
        case category && config["Category#{category}.DestDir"] do
          dir when dir not in [nil, ""] -> dir
          _ -> config["DestDir"]
        end

      problems =
        if category,
          do: [],
          else: [
            "NZBGet has no “#{client.category}” category, so Cantella's downloads would land with everything else. Add it in NZBGet's Settings → Categories."
          ]

      {:ok, %{version: to_string(version), download_dir: dir, problems: problems}}
    else
      {:ok, _} -> {:error, "NZBGet didn't answer as expected"}
      error -> error
    end
  end

  @impl true
  def add(_client, {:magnet, _}, _title), do: {:error, "NZBGet can't download a torrent"}

  def add(client, {:file, bytes}, title) do
    # NZBFilename, Content, Category, Priority, AddToTop, AddPaused,
    # DupeKey, DupeScore, DupeMode, PPParameters.
    params = [
      "#{safe(title)}.nzb",
      Base.encode64(bytes),
      client.category,
      0,
      false,
      false,
      "",
      0,
      "SCORE",
      []
    ]

    case call(client, "append", params) do
      {:ok, id} when is_integer(id) and id > 0 -> {:ok, Integer.to_string(id)}
      {:ok, _} -> {:error, "NZBGet refused the NZB"}
      error -> error
    end
  end

  defp safe(title), do: String.replace(title, ~r{[/\\:*?"<>|]}, "_")

  @impl true
  def items(client) do
    with {:ok, queue} when is_list(queue) <- call(client, "listgroups", [0]),
         {:ok, history} when is_list(history) <- call(client, "history", [false]),
         {:ok, status} when is_map(status) <- call(client, "status") do
      ours = &(String.downcase(to_string(&1["Category"])) == String.downcase(client.category))
      rate = status["DownloadRate"] || 0

      {:ok,
       Enum.map(Enum.filter(queue, ours), &queued(&1, rate)) ++
         Enum.map(Enum.filter(history, ours), &finished/1)}
    else
      {:ok, _} -> {:error, "NZBGet didn't list its jobs"}
      error -> error
    end
  end

  @doc """
  Takes a job out of NZBGet, with its files: from the history, or from
  the queue when it's still there.
  """
  @impl true
  def remove(client, id) do
    id = String.to_integer(id)

    with {:ok, history} when is_list(history) <- call(client, "history", [false]) do
      command =
        if Enum.any?(history, &(&1["NZBID"] == id)),
          do: "HistoryFinalDelete",
          else: "GroupFinalDelete"

      case call(client, "editqueue", [command, 0, "", [id]]) do
        {:ok, true} -> :ok
        {:ok, _} -> {:error, "NZBGet didn't remove it"}
        error -> error
      end
    else
      {:ok, _} -> {:error, "NZBGet didn't list its history"}
      error -> error
    end
  end

  # The queue's statuses: https://nzbget.com/documentation/api/listgroups/
  @postprocessing ~w(PP_QUEUED LOADING_PARS VERIFYING_SOURCES REPAIRING VERIFYING_REPAIRED
                     RENAMING UNPACKING MOVING EXECUTING_SCRIPT PP_FINISHED)

  @doc false
  def queued(group, rate) do
    size = size(group, "FileSize")
    left = size(group, "RemainingSize")
    state = group["Status"]

    status =
      cond do
        state == "PAUSED" -> :paused
        state == "QUEUED" -> :queued
        true -> :downloading
      end

    %{
      ref: Integer.to_string(group["NZBID"]),
      status: status,
      progress:
        cond do
          state in @postprocessing -> 0.99
          size > 0 -> (size - left) / size
          true -> 0.0
        end,
      size: size,
      size_left: left,
      eta_seconds: if(status == :downloading and rate > 0, do: round(left / rate)),
      client_status: state,
      path: nil,
      error: nil
    }
  end

  # The history's statuses: https://nzbget.com/documentation/api/history/
  @doc false
  def finished(entry) do
    state = to_string(entry["Status"])

    {status, error} =
      cond do
        String.starts_with?(state, "SUCCESS") ->
          {:completed, nil}

        # Its files are fine; only a script after it complained.
        state == "WARNING/SCRIPT" ->
          {:completed, nil}

        true ->
          {:failed, "NZBGet couldn't finish it (#{state})"}
      end

    final = entry["FinalDir"]

    %{
      ref: Integer.to_string(entry["NZBID"]),
      status: status,
      progress: 1.0,
      size: size(entry, "FileSize"),
      size_left: 0,
      eta_seconds: nil,
      client_status: state,
      path:
        if(status == :completed, do: if(final in [nil, ""], do: entry["DestDir"], else: final)),
      error: error
    }
  end

  # NZBGet gives sizes as two 32-bit halves.
  defp size(map, name), do: (map["#{name}Hi"] || 0) * 4_294_967_296 + (map["#{name}Lo"] || 0)

  @doc "One JSON-RPC call: `{:ok, result}` or `{:error, message}`."
  def call(client, method, params \\ []) do
    options = [
      method: :post,
      url: client.url <> "/jsonrpc",
      json: %{"method" => method, "params" => params, "id" => System.unique_integer([:positive])}
    ]

    options =
      if client.username in [nil, ""],
        do: options,
        else: Keyword.put(options, :auth, {:basic, "#{client.username}:#{client.password}"})

    case HTTP.request(options) do
      {:ok, %Req.Response{status: 200, body: %{"error" => %{"message" => message}}}} ->
        {:error, "NZBGet: #{message}"}

      {:ok, %Req.Response{status: 200, body: %{"result" => result}}} ->
        {:ok, result}

      {:ok, %Req.Response{status: 401}} ->
        {:error, "NZBGet refused the username or password"}

      {:ok, response} ->
        {:error, "NZBGet #{HTTP.reason(response)}"}

      {:error, exception} ->
        {:error, "NZBGet #{HTTP.reason(exception)}"}
    end
  end
end
