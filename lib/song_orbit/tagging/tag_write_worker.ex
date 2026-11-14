defmodule SongOrbit.Tagging.TagWriteWorker do
  @moduledoc "Writes a Tag Change to its files, one at a time."
  use Oban.Worker, queue: :tags, max_attempts: 1

  @impl true
  def perform(%Oban.Job{args: %{"tag_change_id" => id}}) do
    SongOrbit.Tagging.perform_change(id)
  end
end
