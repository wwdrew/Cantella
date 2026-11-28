defmodule Cantella.RipLogs.Worker do
  @moduledoc "Reads Releases' rip logs, and notices them changing."

  use Oban.Worker,
    queue: :rip_logs,
    max_attempts: 3,
    unique: [period: :infinity, states: [:available, :scheduled, :retryable]]

  @impl Oban.Worker
  def perform(%Oban.Job{args: args}), do: Cantella.RipLogs.perform(args)
end
