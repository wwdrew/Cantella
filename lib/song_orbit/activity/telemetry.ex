defmodule SongOrbit.Activity.Telemetry do
  @moduledoc "Tells the Activity drawer whenever a job starts or finishes."

  @events [[:oban, :job, :start], [:oban, :job, :stop], [:oban, :job, :exception]]

  def attach do
    :telemetry.attach_many(__MODULE__, @events, &__MODULE__.handle_event/4, nil)
  end

  def handle_event(_event, _measurements, _metadata, _config) do
    SongOrbit.Activity.broadcast_change()
  end
end
