defmodule SongOrbit.Conversion.Worker do
  @moduledoc """
  Conversion work on the `:conversion` queue: one Copy per job, several
  at once, then a Scan of the Storage Root once a Conversion's Copies are
  all made.
  """

  use Oban.Worker, queue: :conversion, max_attempts: 3

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"task" => "copy", "copy_file_id" => id}}),
    do: SongOrbit.Conversion.perform_copy(id)

  def perform(%Oban.Job{args: %{"task" => "scan", "storage_root_id" => id}}) do
    case SongOrbit.Conversion.scan_root(id) do
      {:error, :already_scanning} -> {:snooze, 30}
      _ -> :ok
    end
  end
end
