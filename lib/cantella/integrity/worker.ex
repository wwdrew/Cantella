defmodule Cantella.Integrity.Worker do
  @moduledoc false
  use Oban.Worker, queue: :integrity, max_attempts: 3

  @impl true
  def perform(%Oban.Job{args: %{"ids" => ids}} = job), do: Cantella.Integrity.perform(ids, job)
  def perform(%Oban.Job{}), do: Cantella.Integrity.sweep()
end
