defmodule Cantella.Acquisition.Clients.Slskd do
  @moduledoc """
  slskd's API (#131), for Soulseek. A folder is downloaded as one batch
  of its files, into a destination Cantella names: the client's category
  then the batch's id, under slskd's downloads folder. A transfer's
  state is slskd's flags, such as "Completed, Succeeded" or "Queued,
  Remotely".
  """
  @behaviour Cantella.Acquisition.Client

  alias Cantella.Acquisition.HTTP

  @impl true
  def check(client) do
    with {:ok, version} <- version(client),
         {:ok, server} <- get(client, "/server"),
         {:ok, options} <- get(client, "/options") do
      downloads = get_in(options, ["directories", "downloads"])

      problems =
        if server["isLoggedIn"],
          do: [],
          else: [
            "slskd isn't logged in to Soulseek, so nothing can be searched for or downloaded."
          ]

      {:ok, %{version: version, download_dir: downloads, problems: problems}}
    end
  end

  defp version(client) do
    case get(client, "/application") do
      {:ok, %{"version" => %{"current" => current}}} -> {:ok, current}
      {:ok, %{"version" => %{"full" => full}}} -> {:ok, full}
      {:ok, _} -> {:error, "slskd didn't answer as expected"}
      error -> error
    end
  end

  @doc "slskd's downloads folder, as it reports it."
  def downloads_dir(client) do
    case get(client, "/options") do
      {:ok, options} -> get_in(options, ["directories", "downloads"])
      _ -> nil
    end
  end

  @impl true
  def add(_client, {kind, _}, _title) when kind in [:file, :magnet],
    do: {:error, "slskd only downloads from Soulseek"}

  def add(client, {:soulseek, %{username: username, files: files}}, _title) do
    id = Ecto.UUID.generate()

    case request(client,
           method: :post,
           url: "/transfers/downloads/batches",
           json: %{
             id: id,
             username: username,
             files: Enum.map(files, &%{filename: &1.filename, size: &1.size}),
             options: %{destination: destination(client, id)}
           }
         ) do
      {:ok, %Req.Response{status: status}} when status in [200, 201, 207] ->
        {:ok, id}

      {:ok, %Req.Response{status: 404}} ->
        {:error, "#{username} isn't online on Soulseek"}

      {:ok, %Req.Response{status: 429}} ->
        {:error, "slskd is busy; try again in a moment"}

      {:ok, response} ->
        {:error, "slskd #{HTTP.reason(response)}"}

      {:error, exception} ->
        {:error, "slskd #{HTTP.reason(exception)}"}
    end
  end

  # Relative to slskd's downloads folder.
  defp destination(client, id), do: "#{client.category}/#{id}"

  @impl true
  def items(client) do
    with {:ok, users} when is_list(users) <- get(client, "/transfers/downloads"),
         dir when is_binary(dir) <-
           downloads_dir(client) || {:error, "slskd didn't say where it downloads to"} do
      transfers =
        for user <- users,
            directory <- user["directories"] || [],
            file <- directory["files"] || [],
            file["batchId"],
            do: file

      {:ok,
       transfers
       |> Enum.group_by(& &1["batchId"])
       |> Enum.map(fn {batch, files} ->
         item(batch, files, Path.join(dir, destination(client, batch)))
       end)}
    else
      {:ok, _} -> {:error, "slskd didn't list its downloads"}
      error -> error
    end
  end

  @doc false
  # A batch's files folded into one download: finished once every file
  # has succeeded, failed once every file has finished and any failed.
  def item(batch, files, path) do
    states = Enum.map(files, &state(&1["state"]))
    size = files |> Enum.map(&(&1["size"] || 0)) |> Enum.sum()
    done = files |> Enum.map(&(&1["bytesTransferred"] || 0)) |> Enum.sum()
    speed = files |> Enum.map(&(&1["averageSpeed"] || 0)) |> Enum.max(fn -> 0 end)

    status =
      cond do
        Enum.all?(states, &(&1 == :succeeded)) -> :completed
        Enum.all?(states, &(&1 in [:succeeded, :failed])) -> :failed
        Enum.any?(states, &(&1 == :in_progress)) -> :downloading
        true -> :queued
      end

    failed = Enum.filter(files, &(state(&1["state"]) == :failed))

    %{
      ref: batch,
      status: status,
      progress: if(size > 0, do: done / size, else: 0.0),
      size: size,
      size_left: size - done,
      eta_seconds: if(speed > 0, do: round((size - done) / speed)),
      client_status: summary(files),
      path: if(status == :completed, do: path),
      error:
        if(status == :failed,
          do:
            "#{length(failed)} of #{length(files)} files failed: #{failed |> List.first() |> then(&(&1["exception"] || &1["state"]))}"
        ),
      username: files |> List.first() |> Map.get("username"),
      files: files
    }
  end

  # slskd's TransferStates flags, as a string ("Completed, Succeeded") or a number.
  @doc false
  def state(state) when is_integer(state) do
    import Bitwise

    cond do
      (state &&& 16) != 0 and (state &&& 32) != 0 -> :succeeded
      (state &&& 16) != 0 -> :failed
      (state &&& 12) != 0 -> :in_progress
      true -> :queued
    end
  end

  def state(state) when is_binary(state) do
    cond do
      state =~ "Succeeded" -> :succeeded
      state =~ "Completed" -> :failed
      state =~ ~r/InProgress|Initializing/ -> :in_progress
      true -> :queued
    end
  end

  def state(_), do: :queued

  # Like "Queued, Remotely" when every file is the same, else the most
  # telling one.
  defp summary(files) do
    case files |> Enum.map(&to_string(&1["state"])) |> Enum.uniq() do
      [one] -> one
      states -> Enum.find(states, &(&1 =~ "InProgress")) || hd(states)
    end
  end

  @impl true
  def remove(client, batch) do
    with {:ok, users} when is_list(users) <- get(client, "/transfers/downloads") do
      for user <- users,
          directory <- user["directories"] || [],
          file <- directory["files"] || [],
          file["batchId"] == batch do
        request(client,
          method: :delete,
          url:
            "/transfers/downloads/#{URI.encode(file["username"], &URI.char_unreserved?/1)}/#{file["id"]}",
          params: [remove: true]
        )
      end

      :ok
    else
      {:ok, _} -> {:error, "slskd didn't list its downloads"}
      error -> error
    end
  end

  @doc "A GET from slskd's API: `{:ok, body}` or `{:error, message}`."
  def get(client, path, params \\ []) do
    case request(client, url: path, params: params) do
      {:ok, %Req.Response{status: 200, body: body}} ->
        {:ok, body}

      {:ok, %Req.Response{status: 401}} ->
        {:error, "slskd refused the API key"}

      {:ok, %Req.Response{status: 403}} ->
        {:error, "slskd's API key can't do that: it needs to be read-write"}

      {:ok, response} ->
        {:error, "slskd #{HTTP.reason(response)}"}

      {:error, exception} ->
        {:error, "slskd #{HTTP.reason(exception)}"}
    end
  end

  @doc "A request to slskd's API, with its key."
  def request(client, options) do
    options
    |> Keyword.update!(:url, &(client.url <> "/api/v0" <> &1))
    |> Keyword.put(:headers, x_api_key: client.api_key)
    |> HTTP.request()
  end
end
