defmodule Cantella.Library.RootMoveWorker do
  @moduledoc """
  Moves a Release's files to another Storage Root. In the tags queue, so it
  never runs while tags are being written to the same files.
  """
  use Oban.Worker, queue: :tags, max_attempts: 1

  @impl true
  def perform(%Oban.Job{args: args}), do: Cantella.Library.RootMoves.perform(args)
end
