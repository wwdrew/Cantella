defmodule Cantella.MusicBrainz.Worker do
  @moduledoc """
  MusicBrainz work, a few jobs at a time, in a queue for each lane
  (`Cantella.RateLimit.Lanes`). When MusicBrainz isn't answering,
  jobs wait and try again rather than fail.
  """

  use Oban.Worker,
    queue: :musicbrainz_identity,
    max_attempts: 5,
    unique: [period: :infinity, states: [:available, :scheduled, :retryable]]

  @impl Oban.Worker
  def perform(%Oban.Job{args: args}) do
    case Cantella.MusicBrainz.perform(args) do
      {:error, :unavailable} -> {:snooze, 60}
      _done -> :ok
    end
  end
end
