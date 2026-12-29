defmodule Cantella.Accounts.LoginThrottle do
  @moduledoc """
  Slows down password guessing. Two limits, each over 15 minutes:

  - 5 wrong passwords for one username from one address. Someone else
    guessing your password from their address doesn't lock you out of yours
    (#265); that needs the real address behind a proxy, from
    `CantellaWeb.ClientAddress`.
  - 20 wrong passwords from one address, whatever the usernames, so one
    address can't work through a list of them.

  No more are tried until the oldest is 15 minutes old. Held in memory, so
  a restart forgets it.
  """

  use GenServer

  @limit 5
  @address_limit 20
  @window_ms :timer.minutes(15)

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "Whether another password may be tried."
  def allowed?(username, address) do
    length(GenServer.call(__MODULE__, {:recent, key(username, address)})) < @limit and
      length(GenServer.call(__MODULE__, {:recent, {:address, address}})) < @address_limit
  end

  def failed(username, address) do
    GenServer.cast(__MODULE__, {:failed, key(username, address)})
    GenServer.cast(__MODULE__, {:failed, {:address, address}})
  end

  def succeeded(username, address),
    do: GenServer.cast(__MODULE__, {:forget, key(username, address)})

  defp key(username, address), do: {String.downcase(username), address}

  @impl true
  def init(_opts), do: {:ok, %{}}

  @impl true
  def handle_call({:recent, key}, _from, failures) do
    failures = prune(failures)
    {:reply, Map.get(failures, key, []), failures}
  end

  @impl true
  def handle_cast({:failed, key}, failures),
    do: {:noreply, Map.update(prune(failures), key, [now()], &[now() | &1])}

  def handle_cast({:forget, key}, failures), do: {:noreply, Map.delete(failures, key)}

  defp prune(failures) do
    from = now() - @window_ms

    failures
    |> Enum.map(fn {key, times} -> {key, Enum.filter(times, &(&1 > from))} end)
    |> Enum.reject(fn {_key, times} -> times == [] end)
    |> Map.new()
  end

  defp now, do: System.monotonic_time(:millisecond)
end
