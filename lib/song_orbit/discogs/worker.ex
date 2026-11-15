defmodule SongOrbit.Discogs.Worker do
  @moduledoc """
  Discogs work, one job at a time. When Discogs refuses the token or isn't
  answering, jobs wait and try again rather than fail.
  """

  use Oban.Worker,
    queue: :discogs,
    max_attempts: 5,
    unique: [states: [:available, :scheduled, :retryable]]

  @impl Oban.Worker
  def perform(%Oban.Job{args: args}) do
    case SongOrbit.Discogs.perform(args) do
      {:error, :refused} -> {:snooze, 300}
      {:error, :unavailable} -> {:snooze, 60}
      _done -> :ok
    end
  end
end
