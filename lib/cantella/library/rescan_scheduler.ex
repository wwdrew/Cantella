defmodule Cantella.Library.RescanScheduler do
  @moduledoc "Starts the scheduled Scans that are due. Oban cron runs it every few minutes."
  use Oban.Worker, queue: :default, max_attempts: 1

  @impl Oban.Worker
  def perform(_job), do: Cantella.Library.start_due_scans()
end
