defmodule Cantella.StageCounts.Worker do
  @moduledoc false
  use Oban.Worker,
    queue: :default,
    max_attempts: 1,
    unique: [period: :infinity, states: :incomplete]

  @impl true
  def perform(%Oban.Job{}), do: Cantella.StageCounts.count()
end
