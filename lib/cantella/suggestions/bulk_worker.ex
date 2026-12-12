defmodule Cantella.Suggestions.BulkWorker do
  @moduledoc "One album of a bulk fill, or one of its Tag Changes being undone."
  use Oban.Worker, queue: :tags, max_attempts: 1

  @impl true
  def perform(%Oban.Job{args: args}), do: Cantella.Suggestions.Bulk.perform(args)
end
