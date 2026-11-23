defmodule Cantella.Acquisition.Watching do
  @moduledoc false
  # Poll download clients and record progress / imports.

  import Ecto.Query

  alias Cantella.{Authorization, Repo}
  alias Cantella.Accounts.Scope
  alias Cantella.Acquisition.{Client, Download, DownloadClient, Failures, Worker}

  def queue_refresh, do: Oban.insert(Worker.new(%{"task" => "refresh"}))

  @doc """
  Asks each Download Client about Cantella's downloads in it, and updates
  them: progress, time left, finished (with where its files are) or
  failed. A download the client no longer has is marked removed.
  """
  def refresh do
    active = Download.active()

    # Downloads still in their client: those under way, and imported
    # torrents still seeding until it's time to take them out.
    downloads =
      Repo.all(
        from d in Download,
          where:
            not is_nil(d.download_client_id) and
              (d.status in ^active or
                 (d.status == :imported and d.protocol == "torrent" and is_nil(d.cleared_at))),
          preload: :download_client
      )

    downloads
    |> Enum.group_by(& &1.download_client)
    |> Enum.each(fn {client, downloads} ->
      case Client.module(client.kind).items(client) do
        {:ok, items} ->
          by_ref = Map.new(items, &{&1.ref, &1})
          Enum.each(downloads, &update_download(&1, client, item_for(client, &1, by_ref)))

        {:error, _message} ->
          # The client's health check says why; try again next time.
          :ok
      end
    end)

    if downloads != [], do: Cantella.Acquisition.broadcast()
    :ok
  end

  # A Soulseek download can span batches: the first, and each retry.
  defp item_for(%DownloadClient{kind: "slskd"} = client, download, by_ref),
    do: Cantella.Acquisition.Clients.Slskd.combine(client, download.client_ref, by_ref)

  defp item_for(_client, download, by_ref), do: by_ref[download.client_ref]

  # A client can take a moment to list a download it was just given, so
  # one it has never listed is only given up on after a few minutes.
  @listing_grace 5 * 60

  defp update_download(%Download{status: :imported} = download, _client, item) do
    # Stopped by the client once its seeding goal is reached, or gone.
    if is_nil(item) or Map.get(item, :seeding_done, false),
      do: Cantella.Acquisition.Import.clear(download),
      else: download
  end

  defp update_download(download, client, nil) do
    if download.client_status != nil or
         DateTime.diff(DateTime.utc_now(), download.inserted_at) > @listing_grace,
       do: removed(download, client),
       else: download
  end

  defp update_download(download, client, item) do
    case Failures.verdict(download, client, item) do
      :ok -> follow(download, client, item)
      {:retry, files} -> Failures.retry(download, client, files)
      {:fail, reason} -> download |> follow(client, item) |> Failures.fail(reason)
    end
  end

  defp follow(download, client, item) do
    completed = item.status == :completed
    now = DateTime.utc_now()

    download
    |> Ecto.Changeset.change(
      status: item.status,
      progress: item.progress,
      size: item.size || download.size,
      size_left: item.size_left,
      eta_seconds: item.eta_seconds,
      client_status: item.client_status,
      error: item.error,
      remote_path: item.path || download.remote_path,
      local_path: DownloadClient.local_path(client, item.path) || download.local_path,
      completed_at: if(completed, do: download.completed_at || now),
      # When it last got further, for telling it's stalled.
      progress_at:
        if(item.progress > download.progress or is_nil(download.progress_at),
          do: now,
          else: download.progress_at
        )
    )
    |> Repo.update!()
    |> tap(fn updated -> if completed and item.status != :failed, do: queue_import(updated) end)
  end

  @doc "Queues checking and importing a finished Download (#120)."
  def queue_import(%Download{id: id}, release \\ nil) do
    %{"task" => "import", "download_id" => id}
    |> then(&if release, do: Map.put(&1, "release", release), else: &1)
    |> Worker.new()
    |> Oban.insert()
  end

  @doc "After a Scan's cataloguing: moves on Imports whose files are now in the library."
  def after_cataloguing do
    if Repo.exists?(from d in Download, where: d.status == :importing),
      do: Oban.insert(Worker.new(%{"task" => "continue_imports"}))

    :ok
  end

  defp removed(download, client) do
    download
    |> Ecto.Changeset.change(
      status: :removed,
      error: "#{DownloadClient.kind_name(client.kind)} doesn't have it any more."
    )
    |> Repo.update!()
  end

  @doc "Whether anything is being downloaded, so the queue is worth asking about."
  def watching?, do: Repo.exists?(from d in Download, where: d.status in ^Download.active())

  @doc "How many Downloads are under way."
  def active_count,
    do: Repo.aggregate(from(d in Download, where: d.status in ^Download.active()), :count)

  @doc "The Queue: everything not finished with, newest first."
  def queue(%Scope{} = scope) do
    with :ok <- Authorization.authorize(scope, :view_library) do
      {:ok,
       Repo.all(
         from d in Download,
           where: d.status not in ^Download.finished(),
           order_by: [desc: d.inserted_at],
           preload: [:download_client, :artist, :grabbed_by, :release, :storage_root]
       )}
    end
  end

  @doc "History: what was imported, ignored, failed or removed, latest first."
  def history(%Scope{} = scope, limit \\ 200) do
    with :ok <- Authorization.authorize(scope, :view_library) do
      {:ok,
       Repo.all(
         from d in Download,
           where: d.status in ^Download.finished(),
           order_by: [desc: d.updated_at],
           limit: ^limit,
           preload: [:download_client, :artist, :grabbed_by, :decided_by, :release, :storage_root]
       )}
    end
  end

  def get_download!(id),
    do:
      Download
      |> Repo.get!(id)
      |> Repo.preload([
        :download_client,
        :artist,
        :grabbed_by,
        :decided_by,
        :release,
        :storage_root
      ])

  @doc "Downloads waiting for an Editor, for Needs attention."
  def waiting do
    Repo.all(
      from d in Download, where: d.status == :waiting, order_by: d.updated_at, select: d.title
    )
  end

  @doc "Counts for the Overview's Downloads panel."
  def counts do
    Repo.all(from d in Download, group_by: d.status, select: {d.status, count()})
    |> Map.new()
  end
end
