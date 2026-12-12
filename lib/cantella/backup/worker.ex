defmodule Cantella.Backup.Worker do
  @moduledoc false
  use Oban.Worker, queue: :backup, max_attempts: 3

  @impl true
  def perform(job), do: Cantella.Backup.perform(job)
end
