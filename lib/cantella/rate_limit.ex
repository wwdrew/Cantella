defmodule Cantella.RateLimit do
  @moduledoc """
  Spaces requests to one outside service, across the whole app, and decides
  whose turn it is when several want one (ADR-0014).

  A service allows only so many requests (`interval_ms` apart). Everything
  that talks to it asks `wait/2` first, naming a *lane*:

    * `:interactive` goes first, always: someone is waiting on the answer
    * `:identity` finds out what a release or artist *is*
    * `:detail` fills in what's known about an artist
    * `:refresh` keeps old data fresh

  The other lanes share the requests by weight (6 : 3 : 1 unless
  configured), so a long job in one lane can't starve the rest: they take
  turns request by request, not job by job. A lane with nothing waiting
  gives its share to the others, and one that was idle doesn't save it up.

  A caller that doesn't name a lane uses the one set for its process
  (`lane/2`, set for every Oban job by `Cantella.RateLimit.Lanes`), or
  `:interactive` when it has none.
  """

  use GenServer

  @lanes [:interactive, :identity, :detail, :refresh]
  @weighted [:identity, :detail, :refresh]
  @default_weights %{identity: 6, detail: 3, refresh: 1}

  @type lane :: :interactive | :identity | :detail | :refresh

  ## Using it

  @doc "Returns when the next request to `service` may go."
  @spec wait(atom() | pid(), lane() | nil) :: :ok
  def wait(service, lane \\ nil) do
    GenServer.call(server(service), {:wait, normalise(lane || current_lane())}, :infinity)
  end

  @doc "The lane this process's requests use."
  def current_lane, do: Process.get(:rate_limit_lane, :interactive)

  @doc "Sets this process's lane for the rest of its life, as a job does."
  def put_lane(lane), do: Process.put(:rate_limit_lane, normalise(lane))

  @doc "Runs `fun` with this process's requests in `lane`."
  def lane(lane, fun) do
    before = current_lane()
    put_lane(lane)

    try do
      fun.()
    after
      put_lane(before)
    end
  end

  defp normalise(lane) when lane in @lanes, do: lane
  defp normalise(_), do: :refresh

  ## Running it

  @doc """
  Options: `:service` (its interval is read from the app's config for that
  service each time), or `:name` with `:interval_ms`; `:weights` overrides
  the configured weights.
  """
  def start_link(opts) do
    name = opts[:name] || server(Keyword.fetch!(opts, :service))
    GenServer.start_link(__MODULE__, opts, name: name)
  end

  def child_spec(opts) do
    %{
      id: {__MODULE__, opts[:name] || opts[:service]},
      start: {__MODULE__, :start_link, [opts]}
    }
  end

  defp server(service) when is_pid(service), do: service

  defp server(service) when service in [:discogs, :musicbrainz, :acoustid],
    do: Module.concat(__MODULE__, service |> Atom.to_string() |> Macro.camelize())

  defp server(name), do: name

  @impl true
  def init(opts) do
    {:ok,
     %{
       opts: opts,
       last: nil,
       timer: nil,
       queues: Map.new(@lanes, &{&1, :queue.new()}),
       passes: Map.new(@weighted, &{&1, 0.0}),
       clock: 0.0
     }}
  end

  @impl true
  def handle_call({:wait, lane}, {pid, _} = from, state) do
    monitor = Process.monitor(pid)
    state = enqueue(state, lane, {from, monitor})
    {:noreply, dispatch(state)}
  end

  @impl true
  def handle_info(:tick, state), do: {:noreply, dispatch(%{state | timer: nil})}

  # A caller that gave up (its job was cancelled, say) isn't served.
  def handle_info({:DOWN, monitor, :process, _pid, _reason}, state) do
    queues =
      Map.new(state.queues, fn {lane, queue} ->
        {lane, :queue.filter(fn {_from, m} -> m != monitor end, queue)}
      end)

    {:noreply, %{state | queues: queues}}
  end

  # An idle lane comes back at the present: it doesn't owe or collect for
  # the time it had nothing to say.
  defp enqueue(state, lane, entry) do
    idle? = :queue.is_empty(state.queues[lane])

    passes =
      if lane in @weighted and idle?,
        do: Map.update!(state.passes, lane, &max(&1, state.clock)),
        else: state.passes

    %{state | passes: passes, queues: Map.update!(state.queues, lane, &:queue.in(entry, &1))}
  end

  defp dispatch(state) do
    case next_lane(state) do
      nil ->
        state

      lane ->
        wait_ms = wait_ms(state)

        cond do
          wait_ms <= 0 -> state |> grant(lane) |> dispatch()
          state.timer -> state
          true -> %{state | timer: Process.send_after(self(), :tick, wait_ms)}
        end
    end
  end

  defp wait_ms(%{last: nil}), do: 0

  defp wait_ms(state) do
    state.last + interval(state) - System.monotonic_time(:millisecond)
  end

  defp interval(%{opts: opts}) do
    opts[:interval_ms] || Application.fetch_env!(:cantella, opts[:service])[:interval_ms]
  end

  defp next_lane(state) do
    waiting = Enum.reject(@lanes, &:queue.is_empty(state.queues[&1]))

    cond do
      waiting == [] -> nil
      :interactive in waiting -> :interactive
      true -> Enum.min_by(waiting, &state.passes[&1])
    end
  end

  defp grant(state, lane) do
    {{:value, {from, monitor}}, rest} = :queue.out(state.queues[lane])
    Process.demonitor(monitor, [:flush])
    GenServer.reply(from, :ok)

    state = %{state | queues: Map.put(state.queues, lane, rest)}
    state = %{state | last: System.monotonic_time(:millisecond)}

    if lane in @weighted do
      pass = state.passes[lane]
      %{state | clock: pass, passes: Map.put(state.passes, lane, pass + 1 / weight(state, lane))}
    else
      state
    end
  end

  defp weight(%{opts: opts}, lane) do
    weights =
      opts[:weights] ||
        Application.get_env(:cantella, :rate_limit, [])[:weights] || @default_weights

    max(Map.get(Map.new(weights), lane, @default_weights[lane]), 1)
  end
end
