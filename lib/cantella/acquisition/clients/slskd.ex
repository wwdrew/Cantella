defmodule Cantella.Acquisition.Clients.Slskd do
  @moduledoc """
  slskd's API (#131), for Soulseek. A folder is downloaded as one batch
  of its files, into a destination Cantella names: the client's category
  then the batch's id, under slskd's downloads folder. A transfer's
  state is slskd's flags, such as "Completed, Succeeded" or "Queued,
  Remotely". Files asked for again after failing (#134) go in batches of
  their own, into the same destination; the Download's ref lists every
  batch, the first first ("id1,id2").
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
    enqueue(client, id, id, username, files)
  end

  @doc """
  Asks again for a download's failed files (raw transfers, as `items/1`
  gives them), as a new batch into its first batch's destination: the
  Download's new ref, or why not.
  """
  def retry(client, ref, transfers) do
    [first | _] = String.split(ref, ",")
    id = Ecto.UUID.generate()
    username = hd(transfers)["username"]
    files = Enum.map(transfers, &%{filename: &1["filename"], size: &1["size"]})

    # The failed transfers are forgotten, so only the new ones are watched.
    for transfer <- transfers, do: delete_transfer(client, transfer)

    with {:ok, _} <- enqueue(client, id, first, username, files), do: {:ok, ref <> "," <> id}
  end

  defp enqueue(client, id, first, username, files) do
    case request(client,
           method: :post,
           url: "/transfers/downloads/batches",
           json: %{
             id: id,
             username: username,
             files: Enum.map(files, &%{filename: &1.filename, size: &1.size}),
             options: %{destination: destination(client, first)}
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
         batch
         |> item(files, Path.join(dir, destination(client, batch)))
         |> Map.put(:path_root, dir)
       end)}
    else
      {:ok, _} -> {:error, "slskd didn't list its downloads"}
      error -> error
    end
  end

  @doc """
  A Download's item from every batch its ref lists: each file as its
  latest transfer has it, in the first batch's destination.
  """
  def combine(client, ref, by_ref) do
    [first | _] = batches = String.split(ref, ",")

    case batches |> Enum.map(&by_ref[&1]) |> Enum.reject(&is_nil/1) do
      [] ->
        nil

      [%{path_root: root} | _] = items ->
        files =
          items
          |> Enum.flat_map(& &1.files)
          |> Enum.group_by(& &1["filename"])
          |> Enum.map(fn {_name, transfers} ->
            Enum.max_by(transfers, &(&1["requestedAt"] || ""), fn -> hd(transfers) end)
          end)

        first
        |> item(files, Path.join(root, destination(client, first)))
        |> Map.put(:path_root, root)
    end
  end

  @doc false
  # A batch's files folded into one download: finished once every file
  # has succeeded. `failed` are files that failed and can be asked for
  # again; `rejected` files the user refused, which can't.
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

    {rejected, retryable} =
      Enum.split_with(failed, &(to_string(&1["state"]) =~ "Rejected" or &1["state"] == 528))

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
      files: files,
      failed: retryable,
      rejected: rejected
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

  @doc """
  Forgets every transfer of a download's batches, and deletes what
  arrived of a download that didn't finish (Cantella moves finished ones
  away when it imports them).
  """
  @impl true
  def remove(client, ref) do
    batches = String.split(ref, ",")

    with {:ok, users} when is_list(users) <- get(client, "/transfers/downloads") do
      for user <- users,
          directory <- user["directories"] || [],
          file <- directory["files"] || [],
          file["batchId"] in batches,
          do: delete_transfer(client, file)

      # Only ever a batch's own folder, which is named by the UUID
      # Cantella made for it: nothing else is deleted whatever the ref says.
      with {:ok, batch} <- Ecto.UUID.cast(hd(batches)),
           dir when is_binary(dir) and dir != "" <- downloads_dir(client) do
        client
        |> Cantella.Acquisition.DownloadClient.local_path(
          Path.join(dir, destination(client, batch))
        )
        |> File.rm_rf()
      end

      :ok
    else
      {:ok, _} -> {:error, "slskd didn't list its downloads"}
      error -> error
    end
  end

  defp delete_transfer(client, transfer) do
    request(client,
      method: :delete,
      url:
        "/transfers/downloads/#{URI.encode(transfer["username"], &URI.char_unreserved?/1)}/#{transfer["id"]}",
      params: [remove: true]
    )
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
