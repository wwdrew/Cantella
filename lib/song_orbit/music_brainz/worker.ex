defmodule SongOrbit.MusicBrainz.Worker do
  @moduledoc """
  MusicBrainz work, one job at a time. When MusicBrainz isn't answering,
  jobs wait and try again rather than fail.
  """

  use Oban.Worker,
    queue: :musicbrainz,
    max_attempts: 5,
    unique: [states: [:available, :scheduled, :retryable]]

  @impl Oban.Worker
  def perform(%Oban.Job{args: args}) do
    case SongOrbit.MusicBrainz.perform(args) do
      {:error, :unavailable} -> {:snooze, 60}
      _done -> :ok
    end
  end
end
