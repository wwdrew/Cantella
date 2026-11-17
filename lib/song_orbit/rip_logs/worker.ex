defmodule SongOrbit.RipLogs.Worker do
  @moduledoc "Reads Releases' rip logs, and notices them changing."

  use Oban.Worker,
    queue: :rip_logs,
    max_attempts: 3,
    unique: [states: [:available, :scheduled, :retryable]]

  @impl Oban.Worker
  def perform(%Oban.Job{args: args}), do: SongOrbit.RipLogs.perform(args)
end
