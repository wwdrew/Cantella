defmodule Cantella.Discogs.Worker do
  @moduledoc """
  Discogs work, a few jobs at a time, in a queue for each lane
  (`Cantella.RateLimit.Lanes`). When Discogs refuses the token or isn't
  answering, jobs wait and try again rather than fail.
  """

  use Oban.Worker,
    queue: :discogs_identity,
    max_attempts: 5,
    unique: [period: :infinity, states: [:available, :scheduled, :retryable]]

  @impl Oban.Worker
  def perform(%Oban.Job{args: args}) do
    case Cantella.Discogs.perform(args) do
      {:error, :refused} -> {:snooze, 300}
      {:error, :unavailable} -> {:snooze, 60}
      _done -> :ok
    end
  end
end
