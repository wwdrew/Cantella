defmodule Cantella.Recent do
  @moduledoc """
  The last answer to each slow question a page asks, so it can be shown at
  once while it's worked out again behind the page.

  Nothing is kept from being recalculated, so nothing goes stale for longer
  than the calculation takes: `run/2` always works the answer out. What it
  saves is doing that more than once at a time. Callers asking while a run
  is under way wait for one that starts after they asked, and share it, so
  an answer never predates the question.

  Kept in memory only; after a restart each answer is worked out the first
  time it's asked for. Off under test (`config :cantella, :recent_results,
  false`), where tests would see each other's answers.
  """

  use GenServer

  @table __MODULE__

  @doc "The last answer to `key`: `{:ok, value}` or `:none`."
  def get(key), do: if(enabled?(), do: lookup(key), else: :none)

  @doc "Works out the answer to `key` with `fun`, or shares a run that will."
  def run(key, fun), do: if(enabled?(), do: shared(key, fun), else: fun.())

  @doc false
  # The sharing itself, apart from whether it's switched on, for its tests.
  def shared(key, fun) do
    case GenServer.call(__MODULE__, {:join, key}, :infinity) do
      {:done, value} -> value
      :lead -> lead(key, fun)
    end
  end

  @doc false
  def lookup(key) do
    case :ets.lookup(@table, key) do
      [{^key, value}] -> {:ok, value}
      [] -> :none
    end
  end

  defp lead(key, fun) do
    value =
      try do
        fun.()
      catch
        kind, reason ->
          GenServer.cast(__MODULE__, {:abort, key, self()})
          :erlang.raise(kind, reason, __STACKTRACE__)
      end

    :ets.insert(@table, {key, value})
    GenServer.cast(__MODULE__, {:complete, key, self(), value})
    value
  end

  defp enabled?, do: Application.get_env(:cantella, :recent_results, true)

  ## Server

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @impl true
  def init(_) do
    :ets.new(@table, [:named_table, :public, read_concurrency: true])
    {:ok, %{}}
  end

  # One flight per key: the run under way, who shares it, and who asked
  # since it started and so needs the next.
  @impl true
  def handle_call({:join, key}, {pid, _} = from, flights) do
    case flights do
      %{^key => flight} ->
        {:noreply, Map.put(flights, key, %{flight | next: flight.next ++ [from]})}

      _ ->
        {:reply, :lead, Map.put(flights, key, flight(pid, [], []))}
    end
  end

  @impl true
  def handle_cast({:complete, key, pid, value}, flights) do
    case flights do
      %{^key => %{leader: ^pid} = flight} ->
        Process.demonitor(flight.monitor, [:flush])
        for from <- flight.sharing, do: GenServer.reply(from, {:done, value})
        {:noreply, start_next(flights, key, flight.next)}

      _ ->
        {:noreply, flights}
    end
  end

  def handle_cast({:abort, key, pid}, flights), do: {:noreply, abandon(flights, key, pid)}

  @impl true
  def handle_info({:DOWN, _monitor, :process, pid, _reason}, flights) do
    case Enum.find(flights, fn {_key, flight} -> flight.leader == pid end) do
      {key, _flight} -> {:noreply, abandon(flights, key, pid)}
      nil -> {:noreply, flights}
    end
  end

  # The run failed: one of those waiting on it tries instead.
  defp abandon(flights, key, pid) do
    case flights do
      %{^key => %{leader: ^pid} = flight} ->
        Process.demonitor(flight.monitor, [:flush])
        start_next(flights, key, flight.sharing ++ flight.next)

      _ ->
        flights
    end
  end

  defp start_next(flights, key, []), do: Map.delete(flights, key)

  defp start_next(flights, key, [{pid, _} = from | sharing]) do
    GenServer.reply(from, :lead)
    Map.put(flights, key, flight(pid, sharing, []))
  end

  defp flight(pid, sharing, next),
    do: %{leader: pid, monitor: Process.monitor(pid), sharing: sharing, next: next}
end
