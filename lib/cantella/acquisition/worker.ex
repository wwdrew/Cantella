defmodule Cantella.Acquisition.Worker do
  @moduledoc """
  Acquisition's background work (#119): `"refresh"` asks the Download
  Clients how Cantella's downloads are going, every minute while any are
  under way; `"check"` reads Prowlarr's indexers again and checks every
  Download Client's health, hourly. A finished Download is imported in
  steps (#120): `"import"` checks it, `"continue_imports"` tags what a
  Scan has catalogued, and `"finish_import"` adds its cover and
  ReplayGain.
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

  def perform(%Oban.Job{args: %{"task" => "import", "download_id" => id}}) do
    case Cantella.Repo.get(Cantella.Acquisition.Download, id) do
      %{status: :completed} = download -> Cantella.Acquisition.Import.check(download)
      _ -> :ok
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

  def perform(%Oban.Job{args: %{"task" => "check"}}) do
    Acquisition.sync_indexers()
    Acquisition.check_clients()
    :ok
  end
end
