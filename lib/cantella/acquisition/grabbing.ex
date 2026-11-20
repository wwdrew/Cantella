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
    with :ok <- Authorization.authorize(scope, :edit_library),
         {:ok, client} <- client_for(result.protocol),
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

      Cantella.Acquisition.broadcast()
      Cantella.Acquisition.queue_refresh()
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
