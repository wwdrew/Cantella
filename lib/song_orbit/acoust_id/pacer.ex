defmodule SongOrbit.AcoustID.Pacer do
  @moduledoc """
  Spaces AcoustID lookups at least `interval_ms` apart, across the whole
  app, so SongOrbit stays under AcoustID's three requests a second.
  """
  use GenServer

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @doc "Returns when the next request may go."
  def wait, do: GenServer.call(__MODULE__, :wait, :infinity)

  @impl true
  def init(_), do: {:ok, nil}

  @impl true
  def handle_call(:wait, _from, last) do
    interval = Application.fetch_env!(:song_orbit, :acoustid)[:interval_ms]
    now = System.monotonic_time(:millisecond)

    if last && now - last < interval do
      Process.sleep(interval - (now - last))
    end

    {:reply, :ok, System.monotonic_time(:millisecond)}
  end
end
