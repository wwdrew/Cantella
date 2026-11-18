defmodule Cantella.Acquisition.Worker do
  @moduledoc """
  Acquisition's background work (#119): `"refresh"` asks the Download
  Clients how Cantella's downloads are going, every minute while any are
  under way; `"check"` reads Prowlarr's indexers again and checks every
  Download Client's health, hourly. A finished Download is imported in
  steps (#120): `"import"` checks it (or checks it again, against an
  Editor's release when given), `"continue_imports"` tags what a
  Scan has catalogued, and `"finish_import"` adds its cover and
  ReplayGain. Wanted (#121): `"search_wanted"` searches for one entry,
  `"rss_sync"` reads the indexers' feeds every 15 minutes, and
  `"apply_wanted"` wants an Artist's entries as their setting says.
  Soulseek (#131): `"soulseek_sweep"` searches it again, hourly, for
  Wanted entries due another look.
  """
  use Oban.Worker,
    queue: :acquisition,
    max_attempts: 1,
    unique: [period: 30, states: [:available, :scheduled]]

  alias Cantella.Acquisition

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"task" => "refresh"}}) do
    if Acquisition.watching?(), do: Acquisition.refresh(), else: :ok
  end

  def perform(%Oban.Job{args: %{"task" => "import", "download_id" => id} = args}) do
    case Cantella.Repo.get(Cantella.Acquisition.Download, id) do
      %{status: status} = download when status in [:completed, :checking] ->
        Cantella.Acquisition.Import.check(download, release: args["release"])

      _ ->
        :ok
    end

    :ok
  end

  def perform(%Oban.Job{args: %{"task" => "continue_imports"}}),
    do: Cantella.Acquisition.Import.continue()

  def perform(%Oban.Job{args: %{"task" => "finish_import", "download_id" => id}}) do
    case Cantella.Repo.get(Cantella.Acquisition.Download, id) do
      nil -> :ok
      download -> Cantella.Acquisition.Import.finish(download)
    end
  end

  def perform(%Oban.Job{args: %{"task" => "search_wanted", "wanted_id" => id}}) do
    case Cantella.Repo.get(Cantella.Acquisition.Wanted, id) do
      nil -> :ok
      wanted -> Cantella.Acquisition.Wanting.search(wanted)
    end
  end

  def perform(%Oban.Job{args: %{"task" => "rss_sync"}}),
    do: Cantella.Acquisition.Wanting.rss_sync()

  def perform(%Oban.Job{args: %{"task" => "soulseek_sweep"}}),
    do: Cantella.Acquisition.Wanting.soulseek_sweep()

  def perform(%Oban.Job{args: %{"task" => "apply_wanted", "artist_id" => id}}),
    do: Cantella.Acquisition.Wanting.apply_mode(id)

  def perform(%Oban.Job{args: %{"task" => "check"}}) do
    Acquisition.sync_indexers()
    Acquisition.check_clients()
    :ok
  end
end
