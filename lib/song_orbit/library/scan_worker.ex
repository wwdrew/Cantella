defmodule SongOrbit.Library.ScanWorker do
  @moduledoc "Runs a queued Scan. One at a time per Storage Root."

  use Oban.Worker,
    queue: :scans,
    max_attempts: 1,
    unique: [keys: [:storage_root_id], states: :incomplete]

  alias SongOrbit.{Activity, Library}

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"scan_id" => scan_id}} = job) do
    case Library.perform_scan(scan_id, &Activity.report_progress(job, &1, &2)) do
      :ok -> :ok
      {:error, message} -> Activity.fail(job, message)
    end
  end
end
