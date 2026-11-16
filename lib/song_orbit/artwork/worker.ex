defmodule SongOrbit.Artwork.Worker do
  @moduledoc "Checks Releases' art, and notices folder images changing."

  use Oban.Worker,
    queue: :artwork,
    max_attempts: 3,
    unique: [states: [:available, :scheduled, :retryable]]

  @impl Oban.Worker
  def perform(%Oban.Job{args: args}), do: SongOrbit.Artwork.perform(args)
end
