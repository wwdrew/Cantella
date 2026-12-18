defmodule Cantella.Acquisition do
  @moduledoc """
  Finding and downloading music (#118), the way Lidarr does it. Prowlarr
  is only for searching: its indexers are searched one by one through its
  Torznab and Newznab endpoints. Cantella talks to each Download Client
  itself, adding downloads under its own category and watching them, so
  it knows when one finishes and where its files are (#119).

  Changes are broadcast on the `"acquisition"` topic.
  """

  alias Cantella.Accounts.Scope

  alias Cantella.Acquisition.{
    Download,
    DownloadClient,
    Grabbing,
    Indexer,
    Searching,
    Setup,
    Watching
  }

  @topic "acquisition"

  @typep unauthorized :: {:error, :unauthorized}

  @spec subscribe() :: :ok | {:error, term()}
  def subscribe, do: Cantella.Events.subscribe(@topic)
  def broadcast, do: Cantella.Events.broadcast(@topic, {:acquisition, :changed})

  ## Prowlarr

  defdelegate prowlarr(), to: Setup
  defdelegate prowlarr_status(), to: Setup
  defdelegate set_prowlarr(scope, url, api_key), to: Setup
  defdelegate remove_prowlarr(scope), to: Setup
  defdelegate sync_indexers(), to: Setup
  @spec indexers() :: [Indexer.t()]
  defdelegate indexers(), to: Setup
  @spec indexers?() :: boolean()
  defdelegate indexers?(), to: Setup

  ## Indexers added directly (#125)

  @spec get_indexer!(Ecto.UUID.t()) :: Indexer.t()
  defdelegate get_indexer!(id), to: Setup
  @spec get_indexer(term()) :: Indexer.t() | nil
  defdelegate get_indexer(id), to: Setup
  @spec change_indexer(Indexer.t()) :: Ecto.Changeset.t()
  defdelegate change_indexer(indexer), to: Setup
  @spec change_indexer(Indexer.t(), map()) :: Ecto.Changeset.t()
  defdelegate change_indexer(indexer, attrs), to: Setup
  defdelegate save_indexer(scope, indexer, attrs), to: Setup
  @spec delete_indexer(Scope.t(), Indexer.t()) :: :ok | unauthorized
  defdelegate delete_indexer(scope, indexer), to: Setup

  ## Download Clients

  @spec list_clients() :: [DownloadClient.t()]
  defdelegate list_clients(), to: Setup
  @spec get_client!(Ecto.UUID.t()) :: DownloadClient.t()
  defdelegate get_client!(id), to: Setup
  @spec get_client(term()) :: DownloadClient.t() | nil
  defdelegate get_client(id), to: Setup
  @spec change_client() :: Ecto.Changeset.t()
  defdelegate change_client(), to: Setup
  @spec change_client(DownloadClient.t()) :: Ecto.Changeset.t()
  defdelegate change_client(client), to: Setup
  @spec change_client(DownloadClient.t(), map()) :: Ecto.Changeset.t()
  defdelegate change_client(client, attrs), to: Setup
  defdelegate save_client(scope, client, attrs), to: Setup
  @spec delete_client(Scope.t(), DownloadClient.t()) :: :ok | unauthorized
  defdelegate delete_client(scope, client), to: Setup
  defdelegate check_client(client), to: Setup
  defdelegate check_clients(), to: Setup
  @spec configured?() :: boolean()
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
  @spec watching?() :: boolean()
  defdelegate watching?(), to: Watching
  @spec active_download_count() :: non_neg_integer()
  defdelegate active_download_count(), to: Watching, as: :active_count
  @spec wanted_count() :: non_neg_integer()
  defdelegate wanted_count(), to: Cantella.Acquisition.Wanting, as: :waiting_count
  @spec queue(Scope.t()) :: {:ok, [Download.t()]} | unauthorized
  defdelegate queue(scope), to: Watching
  @spec history(Scope.t()) :: {:ok, [Download.t()]} | unauthorized
  defdelegate history(scope), to: Watching
  @spec history(Scope.t(), pos_integer()) :: {:ok, [Download.t()]} | unauthorized
  defdelegate history(scope, limit), to: Watching
  @spec get_download!(Ecto.UUID.t()) :: Download.t()
  defdelegate get_download!(id), to: Watching
  @spec waiting() :: [String.t()]
  defdelegate waiting(), to: Watching
  defdelegate counts(), to: Watching
end
