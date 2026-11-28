defmodule Cantella.Artwork.Worker do
  @moduledoc "Checks Releases' art, and notices folder images changing."

  use Oban.Worker,
    queue: :artwork,
    max_attempts: 3,
    unique: [period: :infinity, states: [:available, :scheduled, :retryable]]

  @impl Oban.Worker
  def perform(%Oban.Job{args: args}) do
    case Cantella.Artwork.perform(args) do
      # A source not answering: try again later.
      {:error, :unavailable} -> {:snooze, 300}
      {:error, :refused} -> {:snooze, 300}
      _done -> :ok
    end
  end
end
