defmodule SongOrbit.Library.ScanWorker do
  @moduledoc "Runs a queued Scan. One at a time per Storage Root."

  use Oban.Worker,
    queue: :scans,
    max_attempts: 1,
    unique: [keys: [:storage_root_id], states: :incomplete]

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"scan_id" => scan_id}}) do
    SongOrbit.Library.perform_scan(scan_id)
  end
end
