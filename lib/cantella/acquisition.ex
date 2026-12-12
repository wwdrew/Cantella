defmodule Cantella.Acquisition do
  @moduledoc """
  Finding and downloading music (#118), the way Lidarr does it. Prowlarr
  is only for searching: its indexers are searched one by one through its
  Torznab and Newznab endpoints. Cantella talks to each Download Client
  itself, adding downloads under its own category and watching them, so
  it knows when one finishes and where its files are (#119).

  Changes are broadcast on the `"acquisition"` topic.
  """

  alias Cantella.Acquisition.{
    Grabbing,
    Searching,
    Setup,
    Watching
  }

  @topic "acquisition"

  def subscribe, do: Cantella.Events.subscribe(@topic)
  def broadcast, do: Cantella.Events.broadcast(@topic, {:acquisition, :changed})

  ## Prowlarr

  defdelegate prowlarr(), to: Setup
  defdelegate prowlarr_status(), to: Setup
  defdelegate set_prowlarr(scope, url, api_key), to: Setup
  defdelegate remove_prowlarr(scope), to: Setup
  defdelegate sync_indexers(), to: Setup
  defdelegate indexers(), to: Setup
  defdelegate indexers?(), to: Setup

  ## Indexers added directly (#125)

  defdelegate get_indexer!(id), to: Setup
  defdelegate get_indexer(id), to: Setup
  defdelegate change_indexer(indexer), to: Setup
  defdelegate change_indexer(indexer, attrs), to: Setup
  defdelegate save_indexer(scope, indexer, attrs), to: Setup
  defdelegate delete_indexer(scope, indexer), to: Setup

  ## Download Clients

  defdelegate list_clients(), to: Setup
  defdelegate get_client!(id), to: Setup
  defdelegate get_client(id), to: Setup
  defdelegate change_client(), to: Setup
  defdelegate change_client(client), to: Setup
  defdelegate change_client(client, attrs), to: Setup
  defdelegate save_client(scope, client, attrs), to: Setup
  defdelegate delete_client(scope, client), to: Setup
  defdelegate check_client(client), to: Setup
  defdelegate check_clients(), to: Setup
  defdelegate configured?(), to: Setup

  ## Searching

  defdelegate search(scope, terms), to: Searching
  defdelegate search(scope, terms, opts), to: Searching
  defdelegate arrange(results), to: Searching
  defdelegate search_indexers(terms), to: Searching
  defdelegate search_indexers(terms, opts), to: Searching
  defdelegate soulseek_automatic?(), to: Searching
  defdelegate set_soulseek_automatic(scope, on), to: Searching

  ## Grabbing

  defdelegate grab(scope, result), to: Grabbing
  defdelegate grab(scope, result, target), to: Grabbing

  ## Watching

  defdelegate queue_refresh(), to: Watching
  defdelegate refresh(), to: Watching
  defdelegate queue_import(download), to: Watching
  defdelegate queue_import(download, release), to: Watching
  defdelegate after_cataloguing(), to: Watching
  defdelegate watching?(), to: Watching
  defdelegate active_download_count(), to: Watching, as: :active_count
  defdelegate wanted_count(), to: Cantella.Acquisition.Wanting, as: :waiting_count
  defdelegate queue(scope), to: Watching
  defdelegate history(scope), to: Watching
  defdelegate history(scope, limit), to: Watching
  defdelegate get_download!(id), to: Watching
  defdelegate waiting(), to: Watching
  defdelegate counts(), to: Watching
end
