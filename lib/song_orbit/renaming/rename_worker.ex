defmodule SongOrbit.Renaming.RenameWorker do
  @moduledoc """
  Carries out a Rename. In the tags queue, so it never runs while tags are
  being written to the same files.
  """
  use Oban.Worker, queue: :tags, max_attempts: 1

  @impl true
  def perform(%Oban.Job{args: %{"rename_id" => id}}) do
    SongOrbit.Renaming.perform(id)
  end
end
