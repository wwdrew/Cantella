defmodule Cantella.RequestCache do
  @moduledoc """
  Asks an outside service a question once. Many releases share an artist,
  so many jobs ask for the same page; this answers all of them from one
  request (ADR-0014).

    * a question already being asked isn't asked again: the second caller
      waits for the first's answer
    * a good answer, or "doesn't exist", is kept for `ttl_ms` and given to
      anyone who asks meanwhile. Failures aren't kept, so the next caller
      tries again.

  Only for reads that anyone would get the same answer to. With
  `ttl_ms: 0` (as in tests) it asks every time.
  """

  use GenServer

  @table __MODULE__
  @sweep_ms 60_000

  @doc """
  The answer to `key`, from `fun` when nobody has it. `fun` returns
  `{:ok, _}` or `{:error, _}`.
  """
  def fetch(key, fun) do
    if ttl() > 0, do: cached(key, fun), else: fun.()
  end

  defp cached(key, fun) do
    case lookup(key) do
      {:ok, result} ->
        result

      :miss ->
        case GenServer.call(__MODULE__, {:join, key}, :infinity) do
          {:done, result} -> result
          :retry -> cached(key, fun)
          :lead -> lead(key, fun)
        end
    end
  end

  defp lead(key, fun) do
    result =
      try do
        fun.()
      catch
        kind, reason ->
          GenServer.cast(__MODULE__, {:abort, key})
          :erlang.raise(kind, reason, __STACKTRACE__)
      end

    if keep?(result), do: :ets.insert(@table, {key, now() + ttl(), result})
    GenServer.cast(__MODULE__, {:complete, key, result})
    result
  end

  defp keep?({:ok, _}), do: true
  defp keep?({:error, :not_found}), do: true
  defp keep?(_), do: false

  defp lookup(key) do
    case :ets.lookup(@table, key) do
      [{^key, expires, result}] -> if expires > now(), do: {:ok, result}, else: :miss
      [] -> :miss
    end
  end

  @doc "Forgets everything kept."
  def clear, do: :ets.delete_all_objects(@table)

  defp ttl, do: config()[:ttl_ms] || 0
  defp max_entries, do: config()[:max_entries] || 500
  defp config, do: Application.get_env(:cantella, :request_cache, [])
  defp now, do: System.monotonic_time(:millisecond)

  ## Server

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @impl true
  def init(_) do
    :ets.new(@table, [:named_table, :public, read_concurrency: true])
    Process.send_after(self(), :sweep, @sweep_ms)
    {:ok, %{in_flight: %{}}}
  end

  @impl true
  def handle_call({:join, key}, {pid, _} = from, state) do
    case state.in_flight do
      %{^key => flight} ->
        flight = %{flight | waiters: [from | flight.waiters]}
        {:noreply, put_in(state.in_flight[key], flight)}

      _ ->
        monitor = Process.monitor(pid)
        {:reply, :lead, put_in(state.in_flight[key], %{monitor: monitor, waiters: []})}
    end
  end

  @impl true
  def handle_cast({:complete, key, result}, state),
    do: {:noreply, finish(state, key, {:done, result})}

  def handle_cast({:abort, key}, state), do: {:noreply, finish(state, key, :retry)}

  # A leader that died without answering: its waiters ask again.
  @impl true
  def handle_info({:DOWN, monitor, :process, _pid, _reason}, state) do
    case Enum.find(state.in_flight, fn {_key, flight} -> flight.monitor == monitor end) do
      {key, _flight} -> {:noreply, finish(state, key, :retry)}
      nil -> {:noreply, state}
    end
  end

  def handle_info(:sweep, state) do
    now = now()
    :ets.select_delete(@table, [{{:_, :"$1", :_}, [{:<, :"$1", now}], [true]}])
    if :ets.info(@table, :size) > max_entries(), do: :ets.delete_all_objects(@table)
    Process.send_after(self(), :sweep, @sweep_ms)
    {:noreply, state}
  end

  defp finish(state, key, reply) do
    case Map.pop(state.in_flight, key) do
      {nil, _} ->
        state

      {flight, in_flight} ->
        Process.demonitor(flight.monitor, [:flush])
        for waiter <- Enum.reverse(flight.waiters), do: GenServer.reply(waiter, reply)
        %{state | in_flight: in_flight}
    end
  end
end
