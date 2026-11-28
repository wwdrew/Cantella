defmodule Cantella.ReplayGain.Worker do
  @moduledoc "Measures Releases' loudness for ReplayGain, and notices their audio changing."

  use Oban.Worker,
    queue: :replaygain,
    max_attempts: 3,
    unique: [period: :infinity, states: [:available, :scheduled, :retryable]]

  @impl Oban.Worker
  def perform(%Oban.Job{args: args}), do: Cantella.ReplayGain.perform(args)
end
