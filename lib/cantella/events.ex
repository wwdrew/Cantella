defmodule Cantella.Events do
  @moduledoc """
  Subscribing to and broadcasting the app's PubSub topics, in one place.

  In the app, these are `Phoenix.PubSub` as they are. Under test
  (`config :cantella, :scope_events_to_tests, true`) every test's
  processes, and the LiveViews and tasks they start, hear only that
  test's broadcasts. Tests run at once, and the topics are app-wide:
  without this, one test's tag write woke Overview and the sidebar counts
  in every other test, which then queried at random moments, were killed
  mid-query as their own test ended, and the cancel landed on whichever
  test had the connection next.

  A test marks itself with `own_events/0` (DataCase and ConnCase do).
  A process belongs to the first test found on its `$callers` chain;
  processes of no test (the app's own) hear and send app-wide.
  """

  @pubsub Cantella.PubSub
  @scoped Application.compile_env(:cantella, :scope_events_to_tests, false)
  @mark :cantella_events_test

  @doc "Subscribes the caller to `topic`."
  def subscribe(topic) do
    if @scoped,
      do: Phoenix.PubSub.subscribe(@pubsub, scoped(topic, test())),
      else: Phoenix.PubSub.subscribe(@pubsub, topic)
  end

  @doc "Broadcasts `message` on `topic`."
  def broadcast(topic, message) do
    if @scoped do
      # The app's own processes hear everything; a test's only its own.
      result = Phoenix.PubSub.broadcast(@pubsub, topic, message)

      case test() do
        nil -> result
        test -> Phoenix.PubSub.broadcast(@pubsub, scoped(topic, test), message)
      end
    else
      Phoenix.PubSub.broadcast(@pubsub, topic, message)
    end
  end

  @doc "Marks the calling test process as the owner of its events (tests only)."
  def own_events, do: Process.put(@mark, true)

  defp scoped(topic, nil), do: topic
  defp scoped(topic, test), do: "#{topic}@#{inspect(test)}"

  # The test this process belongs to: itself, or the first on its
  # `$callers` chain, a few links up (LiveView → test, task → LiveView).
  defp test, do: find([self()], 4)

  defp find(_pids, 0), do: nil
  defp find([], _depth), do: nil

  defp find(pids, depth) do
    Enum.find_value(pids, fn pid -> if marked?(pid), do: pid end) ||
      find(Enum.flat_map(pids, &callers/1), depth - 1)
  end

  defp marked?(pid) when pid == self(), do: Process.get(@mark) == true
  defp marked?(pid), do: dictionary(pid)[@mark] == true

  defp callers(pid) when pid == self(), do: Process.get(:"$callers", [])
  defp callers(pid), do: Keyword.get(dictionary(pid), :"$callers", [])

  defp dictionary(pid) do
    case Process.info(pid, :dictionary) do
      {:dictionary, dict} -> dict
      nil -> []
    end
  end
end
