defmodule Cantella.AcoustID.Worker do
  @moduledoc """
  AcoustID work, one job at a time. When AcoustID refuses the key or isn't
  answering, jobs wait and try again rather than fail.
  """

  use Oban.Worker,
    queue: :acoustid,
    max_attempts: 5,
    unique: [period: :infinity, states: [:available, :scheduled, :retryable]]

  @impl Oban.Worker
  def perform(%Oban.Job{args: args}) do
    case Cantella.AcoustID.perform(args) do
      {:error, :refused} -> {:snooze, 300}
      {:error, :unavailable} -> {:snooze, 60}
      _done -> :ok
    end
  end
end
