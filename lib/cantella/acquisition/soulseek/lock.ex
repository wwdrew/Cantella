defmodule Cantella.Acquisition.Soulseek.Lock do
  @moduledoc """
  One Soulseek search at a time (slskd refuses a second), at least
  `interval_ms` after the last one ended, across the whole app, as
  Soularr spaces its searches. Whoever holds it and dies lets it go.
  """
  use GenServer

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @doc "Runs `fun` holding the lock."
  def run(fun) do
    :ok = GenServer.call(__MODULE__, :acquire, :infinity)

    try do
      fun.()
    after
      GenServer.cast(__MODULE__, {:release, self()})
    end
  end

  @impl true
  def init(_), do: {:ok, %{holder: nil, queue: :queue.new(), ended: nil}}

  @impl true
  def handle_call(:acquire, {pid, _} = from, %{holder: nil} = state) do
    pause(state.ended)
    {:noreply, grant(state, from, pid)}
  end

  def handle_call(:acquire, from, state),
    do: {:noreply, %{state | queue: :queue.in(from, state.queue)}}

  @impl true
  def handle_cast({:release, pid}, %{holder: {pid, ref}} = state) do
    Process.demonitor(ref, [:flush])
    {:noreply, next(%{state | holder: nil, ended: now()})}
  end

  def handle_cast({:release, _pid}, state), do: {:noreply, state}

  @impl true
  def handle_info({:DOWN, ref, :process, _pid, _}, %{holder: {_, ref}} = state),
    do: {:noreply, next(%{state | holder: nil, ended: now()})}

  def handle_info({:DOWN, _ref, :process, pid, _}, state) do
    queue = :queue.filter(fn {waiting, _} -> waiting != pid end, state.queue)
    {:noreply, %{state | queue: queue}}
  end

  defp next(state) do
    case :queue.out(state.queue) do
      {{:value, {pid, _} = from}, queue} ->
        pause(state.ended)
        grant(%{state | queue: queue}, from, pid)

      {:empty, _} ->
        state
    end
  end

  defp grant(state, from, pid) do
    GenServer.reply(from, :ok)
    %{state | holder: {pid, Process.monitor(pid)}}
  end

  defp pause(nil), do: :ok

  defp pause(ended) do
    interval = Application.get_env(:cantella, :acquisition, [])[:soulseek_interval_ms] || 5_000
    wait = interval - (now() - ended)
    if wait > 0, do: Process.sleep(wait)
  end

  defp now, do: System.monotonic_time(:millisecond)
end
