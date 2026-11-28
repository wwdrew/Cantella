defmodule Cantella.Library.InspectWorker do
  @moduledoc """
  Reads technical info and tags for a Storage Root's new and changed files.
  One may wait while another runs, so files changed mid-run aren't skipped.
  """

  use Oban.Worker,
    queue: :inspect,
    max_attempts: 3,
    unique: [
      period: :infinity,
      keys: [:storage_root_id],
      states: [:available, :scheduled, :retryable]
    ]

  alias Cantella.{Activity, Library}

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"storage_root_id" => root_id}} = job) do
    Library.perform_inspection(root_id, &Activity.report_progress(job, &1, &2))
  end
end
