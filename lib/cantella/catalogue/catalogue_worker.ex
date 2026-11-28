defmodule Cantella.Catalogue.CatalogueWorker do
  @moduledoc """
  Updates the catalogue from a Storage Root's newly read files. Runs one at
  a time across all roots, since roots share Artists and Releases.
  """

  use Oban.Worker,
    queue: :catalogue,
    max_attempts: 3,
    unique: [
      period: :infinity,
      keys: [:storage_root_id],
      states: [:available, :scheduled, :retryable]
    ]

  alias Cantella.{Activity, Catalogue}

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"storage_root_id" => root_id}} = job) do
    Catalogue.perform_cataloguing(root_id, &Activity.report_progress(job, &1, &2))
  end
end
