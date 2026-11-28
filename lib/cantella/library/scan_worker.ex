defmodule Cantella.Library.ScanWorker do
  @moduledoc """
  Runs a queued Scan. One at a time per Storage Root, and never while files
  in it are being renamed, so it doesn't see them half moved.
  """

  use Oban.Worker,
    queue: :scans,
    max_attempts: 1,
    unique: [period: :infinity, keys: [:storage_root_id], states: :incomplete]

  alias Cantella.{Activity, Library}

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"scan_id" => scan_id}} = job) do
    if renaming?(scan_id), do: {:snooze, 5}, else: scan(scan_id, job)
  end

  defp renaming?(scan_id) do
    case Cantella.Repo.get(Cantella.Library.Scan, scan_id) do
      nil -> false
      scan -> Cantella.Renaming.renaming?(scan.storage_root_id)
    end
  end

  defp scan(scan_id, job) do
    case Library.perform_scan(scan_id, &Activity.report_progress(job, &1, &2)) do
      :ok ->
        Cantella.Conversion.link_scanned()
        Cantella.RipLogs.queue_sweep()
        Cantella.ReplayGain.queue_sweep()
        :ok

      {:error, message} ->
        Activity.fail(job, message)
    end
  end
end
