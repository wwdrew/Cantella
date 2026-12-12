defmodule Cantella.Catalogue.RunTest do
  use ExUnit.Case, async: true

  alias Cantella.Catalogue.Run

  test "each question is asked once a run, and again in the next" do
    ask = fn run ->
      Run.memo(run, :key, fn ->
        send(self(), :asked)
        :answer
      end)
    end

    for _ <- 1..2 do
      Run.with_run(fn run ->
        assert ask.(run) == :answer
        assert ask.(run) == :answer
      end)

      assert_received :asked
      refute_received :asked
    end
  end

  test "an answer of nil is remembered too" do
    Run.with_run(fn run ->
      assert Run.memo(run, :k, fn -> nil end) == nil
      assert Run.memo(run, :k, fn -> flunk("asked again") end) == nil
    end)
  end

  test "without a run nothing is remembered" do
    assert Run.memo(nil, :k, fn -> 1 end) == 1
    assert Run.memo(nil, :k, fn -> 2 end) == 2
    assert Run.touch(nil, "id") == :ok
  end

  test "touched Releases are each noted once" do
    Run.with_run(fn run ->
      for id <- ["a", "b", "a"], do: Run.touch(run, id)
      assert Run.releases(run) == MapSet.new(["a", "b"])
    end)
  end
end
