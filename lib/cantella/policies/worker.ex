defmodule Cantella.Policies.Worker do
  @moduledoc false
  # Scheduled Policy propose pass — never writes files.
  use Oban.Worker, queue: :default, max_attempts: 1

  @impl Oban.Worker
  def perform(_job), do: Cantella.Policies.run_due()
end
