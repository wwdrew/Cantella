defmodule Cantella.Acquisition.Failures do
  @moduledoc """
  Failed Download Handling (#123, #134, decision 11), as Lidarr's: a
  download that fails is put on the Blocklist with why, taken out of its
  client with its files, and, when it was Wanted, searched for again, so
  the next-best result is tried.

  A download fails when its client says so, when it stalls (a torrent
  with no progress for 24 hours; a Soulseek download queued remotely for
  6 hours, or with no bytes for an hour; each a setting, 0 for never),
  when a Soulseek user rejects it, or when a Soulseek file still fails
  after 3 retries. An ignored Import is given up on the same way.
  """

  import Ecto.Query

  alias Cantella.{Repo, Settings}
  alias Cantella.Acquisition
  alias Cantella.Acquisition.{Blocklist, Client, Download, DownloadClient, Wanted, Wanting}
  alias Cantella.Acquisition.Clients.Slskd

  @retries 3

  @settings %{
    "torrent_stall_hours" => 24,
    "soulseek_queue_hours" => 6,
    "soulseek_idle_hours" => 1,
    "soulseek_user_days" => 7
  }

  @doc "A failure setting's value, in hours (or days, for users)."
  def setting(key) when is_map_key(@settings, key), do: Settings.get(key, @settings[key])

  def set(%Cantella.Accounts.Scope{} = scope, key, value)
      when is_map_key(@settings, key) and is_integer(value) and value >= 0 and value <= 720 do
    with :ok <- Cantella.Authorization.authorize(scope, :manage_settings),
         do: Settings.put(key, value)
  end

  def set(_scope, _key, _value), do: {:error, :invalid}

  @doc """
  What to do about a download, given what its client says now: `:ok`,
  `{:retry, files}` (Soulseek files to ask for again) or `{:fail, why}`.
  """
  def verdict(download, client, item) do
    now = DateTime.utc_now()

    cond do
      item.status == :failed and download.protocol != "soulseek" ->
        {:fail, item.error || "#{DownloadClient.kind_name(client.kind)} couldn't download it"}

      download.protocol == "soulseek" ->
        soulseek(download, item, now)

      download.protocol == "torrent" and item.status == :downloading and
          stalled?(download, item, setting("torrent_stall_hours"), now) ->
        {:fail, "No progress for #{setting("torrent_stall_hours")} hours"}

      true ->
        :ok
    end
  end

  defp soulseek(download, item, now) do
    user = item[:username] || "The user"

    cond do
      item[:rejected] not in [nil, []] ->
        {:fail, "#{user} rejected it"}

      item[:failed] not in [nil, []] and download.retries < @retries ->
        {:retry, item.failed}

      item[:failed] not in [nil, []] ->
        {:fail, "#{length(item.failed)} files still failed after #{@retries} retries"}

      item.status == :queued and String.contains?(item.client_status || "", "Remotely") and
        hours(setting("soulseek_queue_hours")) > 0 and
          DateTime.diff(now, download.inserted_at) > hours(setting("soulseek_queue_hours")) ->
        {:fail, "Still in #{user}'s queue after #{setting("soulseek_queue_hours")} hours"}

      item.status == :downloading and
          stalled?(download, item, setting("soulseek_idle_hours"), now) ->
        {:fail, "Nothing arrived from #{user} for #{setting("soulseek_idle_hours")} hours"}

      true ->
        :ok
    end
  end

  defp stalled?(_download, _item, 0, _now), do: false

  defp stalled?(download, item, limit, now) do
    since =
      if item.progress > download.progress,
        do: now,
        else: download.progress_at || download.inserted_at

    DateTime.diff(now, since) > hours(limit)
  end

  defp hours(n), do: n * 3600

  @doc "Asks for a Soulseek download's failed files again, from the same user."
  def retry(download, client, files) do
    case Slskd.retry(client, download.client_ref, files) do
      {:ok, ref} ->
        download
        |> Ecto.Changeset.change(client_ref: ref, retries: download.retries + 1, error: nil)
        |> Repo.update!()

      {:error, reason} ->
        fail(download, reason)
    end
  end

  @doc """
  Gives up on a download (`status` :failed, or :ignored for an Import an
  Editor ignored): on the Blocklist, out of its client with its files,
  and searched for again when it was Wanted.
  """
  def fail(%Download{} = download, reason, opts \\ []) do
    download = Repo.preload(download, [:download_client, :wanted], force: true)
    Blocklist.add(download, reason, opts[:user_id])

    with %DownloadClient{} = client <- download.download_client do
      Client.module(client.kind).remove(client, download.client_ref)
    end

    download =
      download
      |> Ecto.Changeset.change(
        status: Keyword.get(opts, :status, :failed),
        error: reason,
        cleared_at: DateTime.utc_now(),
        decided_by_id: opts[:user_id] || download.decided_by_id
      )
      |> Repo.update!()

    with %Wanted{fulfilled_at: nil} = wanted <- download.wanted do
      Wanting.queue_search(wanted)
    end

    Acquisition.broadcast()
    download
  end

  @doc "Downloads that failed, for History and Needs attention."
  def failed_count, do: Repo.aggregate(from(d in Download, where: d.status == :failed), :count)
end
