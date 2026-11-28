defmodule Cantella.RipLogs.VerifyWorker do
  @moduledoc "Checks a Release's files against its rip logs, one Release at a time."

  use Oban.Worker,
    queue: :rip_verify,
    max_attempts: 3,
    unique: [
      period: :infinity,
      keys: [:release_id, :force],
      states: [:available, :scheduled, :retryable]
    ]

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"release_id" => release_id} = args}),
    do: Cantella.RipLogs.verify(release_id, force: args["force"] == true)
end
