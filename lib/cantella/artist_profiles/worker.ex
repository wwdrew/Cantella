defmodule Cantella.ArtistProfiles.Worker do
  @moduledoc "Looks up Artists' photos and summaries, a few at a time."

  use Oban.Worker,
    queue: :artist_profiles,
    max_attempts: 3,
    unique: [period: :infinity, states: [:available, :scheduled, :retryable]]

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"task" => "queue_due"}}) do
    Cantella.ArtistProfiles.queue_due()
    :ok
  end

  def perform(%Oban.Job{args: %{"artist_id" => id}}) do
    if Cantella.ArtistProfiles.enabled?() do
      case Cantella.ArtistProfiles.refresh(id) do
        # A source not answering: try again later.
        {:error, :unavailable} -> {:snooze, 600}
        _done -> :ok
      end
    else
      :ok
    end
  end
end
