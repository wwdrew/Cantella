defmodule Cantella.RecentTest do
  use ExUnit.Case, async: true

  alias Cantella.Recent

  defp key, do: {__MODULE__, System.unique_integer()}

  # A run that waits to be told to finish, reporting that it started.
  defp run(key, name) do
    test = self()

    Task.async(fn ->
      Recent.shared(key, fn ->
        send(test, {:started, name, self()})

        receive do
          {:finish, value} -> value
        end
      end)
    end)
  end

  test "keeps the last answer" do
    key = key()
    assert Recent.lookup(key) == :none
    assert Recent.shared(key, fn -> 1 end) == 1
    assert Recent.lookup(key) == {:ok, 1}
    assert Recent.shared(key, fn -> 2 end) == 2
    assert Recent.lookup(key) == {:ok, 2}
  end

  test "those who ask during a run share the next one, never the one under way" do
    key = key()
    first = run(key, :first)
    assert_receive {:started, :first, leader}

    second = run(key, :second)
    third = run(key, :third)
    refute_receive {:started, _, _}, 100

    send(leader, {:finish, :old})
    assert Task.await(first) == :old

    assert_receive {:started, name, next}
    refute_receive {:started, _, _}, 100
    send(next, {:finish, :new})

    assert Task.await(second) == :new
    assert Task.await(third) == :new
    assert name in [:second, :third]
  end

  test "when a run fails, one of those waiting tries" do
    key = key()
    test = self()

    {failing, monitor} =
      spawn_monitor(fn ->
        Recent.shared(key, fn ->
          send(test, :failing_started)

          receive do
            :fail -> exit(:boom)
          end
        end)
      end)

    assert_receive :failing_started
    waiting = run(key, :waiting)
    refute_receive {:started, _, _}, 100

    send(failing, :fail)
    assert_receive {:DOWN, ^monitor, :process, _, :boom}
    assert_receive {:started, :waiting, leader}
    send(leader, {:finish, :recovered})
    assert Task.await(waiting) == :recovered
  end
end
