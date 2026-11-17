defmodule SongOrbit.ReplayGain.Worker do
  @moduledoc "Measures Releases' loudness for ReplayGain, and notices their audio changing."

  use Oban.Worker,
    queue: :replaygain,
    max_attempts: 3,
    unique: [states: [:available, :scheduled, :retryable]]

  @impl Oban.Worker
  def perform(%Oban.Job{args: args}), do: SongOrbit.ReplayGain.perform(args)
end
