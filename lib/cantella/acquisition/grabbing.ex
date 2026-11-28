defmodule Cantella.Acquisition.Grabbing do
  @moduledoc false
  # Send a search result to a Download Client and start watching it.

  import Ecto.Query

  alias Cantella.{Authorization, Repo}
  alias Cantella.Accounts.Scope
  alias Cantella.Acquisition.{Client, Download, DownloadClient, Prowlarr}

  @doc """
  Sends a result to the first enabled Download Client for its protocol,
  under Cantella's category, and starts watching it. `target` is what it
  was grabbed for (see `Download`), or `%{}`.
  """
  def grab(%Scope{} = scope, %Cantella.Acquisition.Result{} = result, target \\ %{}) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      # One at a time per result, so two grabs of it (a double click, or a
      # wanted search racing a manual one) can't both pass the check below.
      Repo.transact(fn ->
        Repo.query!("select pg_advisory_xact_lock(hashtext($1))", [lock_key(result)])

        case in_flight(result) do
          %Download{} = existing -> {:ok, existing}
          nil -> send_to_client(scope, result, target)
        end
      end)
      |> tap(fn
        {:ok, _} ->
          Cantella.Acquisition.broadcast()
          Cantella.Acquisition.queue_refresh()

        _ ->
          :ok
      end)
    end
  end

  # What a Download is still doing, so grabbing the same result again would
  # only fetch it twice. A finished, failed or removed one can be grabbed again.
  @in_flight [:queued, :downloading, :paused, :completed, :checking, :waiting, :importing]

  defp in_flight(result) do
    query = from d in Download, where: d.status in ^@in_flight, limit: 1, order_by: d.inserted_at

    query =
      if result.guid,
        do: where(query, [d], d.guid == ^result.guid),
        else: where(query, [d], d.title == ^result.title and d.protocol == ^result.protocol)

    Repo.one(query)
  end

  defp lock_key(result), do: "grab:" <> (result.guid || "#{result.protocol}:#{result.title}")

  defp send_to_client(scope, result, target) do
    with {:ok, client} <- client_for(result.protocol),
         {:ok, payload} <- payload(result),
         {:ok, ref} <- Client.module(client.kind).add(client, payload, result.title) do
      download =
        %Download{
          download_client_id: client.id,
          client_ref: ref,
          title: result.title,
          protocol: result.protocol,
          indexer:
            if(result.soulseek, do: "Soulseek: #{result.soulseek.username}", else: result.indexer),
          indexer_id: result.indexer_id,
          guid: result.guid,
          info_url: result.info_url,
          size: result.size,
          status: :queued,
          grabbed_by_id: scope.user.id
        }
        |> struct(Map.take(target, target_fields()))
        |> Repo.insert!(
          on_conflict: {:replace, [:status, :error, :progress, :updated_at]},
          conflict_target: [:download_client_id, :client_ref]
        )

      {:ok, download}
    end
  end

  defp target_fields,
    do:
      ~w(artist_id target_source target_type target_id target_title edition_type edition_id edition_title wanted_id automatic)a

  defp client_for(protocol) do
    from(c in DownloadClient, where: c.enabled, order_by: [c.priority, c.name])
    |> Repo.all()
    |> Enum.find(&(DownloadClient.protocol(&1.kind) == protocol))
    |> case do
      nil ->
        {:error,
         "There's no Download Client for #{protocol_name(protocol)}. Add one in Settings → Acquisition."}

      client ->
        {:ok, client}
    end
  end

  defp protocol_name("torrent"), do: "torrents"
  defp protocol_name("usenet"), do: "Usenet"
  defp protocol_name("soulseek"), do: "Soulseek"

  # A torrent's magnet link is enough when the indexer gives one with its
  # hash; otherwise the .torrent or .nzb comes through Prowlarr.
  defp payload(%{protocol: "torrent", magnet_url: "magnet:" <> _ = magnet}),
    do: {:ok, {:magnet, magnet}}

  # A Soulseek folder is its user's files, asked for from them.
  defp payload(%{soulseek: %{username: username, files: files}}),
    do: {:ok, {:soulseek, %{username: username, files: files}}}

  defp payload(result) do
    case Prowlarr.fetch(result.download_url) do
      {:ok, payload} -> {:ok, payload}
      {:error, message} -> {:error, "The download from #{result.indexer} #{message}."}
    end
  end
end
