defmodule Cantella.RateLimitTest do
  use ExUnit.Case, async: true

  alias Cantella.RateLimit
  alias Cantella.RateLimit.Lanes

  @interval 20

  defp limiter(opts \\ []) do
    name = :"limiter_#{System.unique_integer([:positive])}"
    start_supervised!({RateLimit, [name: name, interval_ms: @interval] ++ opts})
    name
  end

  # Asks in `lane`; says so when it's let go.
  defp ask(server, lane, tag) do
    me = self()

    spawn_link(fn ->
      RateLimit.wait(server, lane)
      send(me, {:go, tag, System.monotonic_time(:millisecond)})
    end)
  end

  defp granted(count) do
    for _ <- 1..count do
      assert_receive {:go, tag, at}, 2_000
      {tag, at}
    end
  end

  test "requests are spaced by the interval" do
    server = limiter()
    for n <- 1..4, do: ask(server, :identity, n)

    times = granted(4) |> Enum.map(&elem(&1, 1))
    gaps = times |> Enum.chunk_every(2, 1, :discard) |> Enum.map(fn [a, b] -> b - a end)

    assert Enum.all?(gaps, &(&1 >= @interval - 3))
  end

  test "an interactive request goes before those already waiting" do
    server = limiter()
    ask(server, :refresh, :first)
    # The first goes at once; these wait.
    assert [{:first, _}] = granted(1)

    for n <- 1..3, do: ask(server, :refresh, {:refresh, n})
    Process.sleep(3)
    ask(server, :interactive, :someone_waiting)

    assert [{:someone_waiting, _} | _] = granted(4)
  end

  test "lanes share the requests by weight, and none is starved" do
    server = limiter(weights: %{identity: 3, detail: 1, refresh: 1}, interval_ms: 2)
    ask(server, :refresh, :opening)
    assert [{:opening, _}] = granted(1)

    for n <- 1..12, do: ask(server, :identity, {:identity, n})
    for n <- 1..12, do: ask(server, :detail, {:detail, n})
    Process.sleep(3)

    first_eight = granted(8) |> Enum.map(fn {{lane, _}, _} -> lane end)

    assert Enum.count(first_eight, &(&1 == :identity)) in 5..7
    assert Enum.count(first_eight, &(&1 == :detail)) in 1..3
    # Detail gets a turn early, not only once identity is done.
    assert :detail in Enum.take(first_eight, 5)
  end

  test "a lane that has nothing waiting gives its share to the others" do
    server = limiter(interval_ms: 2)
    for n <- 1..6, do: ask(server, :refresh, n)

    assert 6 == length(granted(6))
  end

  test "a lane that was idle doesn't get to catch up on what it missed" do
    server = limiter(weights: %{identity: 1, detail: 1, refresh: 1}, interval_ms: 2)

    # Identity alone for a while...
    for n <- 1..10, do: ask(server, :identity, {:identity, n})
    granted(10)

    # ...then both. Detail doesn't get ten turns in a row for the wait.
    for n <- 1..6, do: ask(server, :identity, {:identity, n})
    for n <- 1..6, do: ask(server, :detail, {:detail, n})

    lanes = granted(12) |> Enum.map(fn {{lane, _}, _} -> lane end)
    first_six = Enum.take(lanes, 6)

    assert Enum.count(first_six, &(&1 == :detail)) <= 4
    assert Enum.count(first_six, &(&1 == :identity)) >= 2
  end

  test "someone who stops waiting isn't served" do
    server = limiter()
    ask(server, :refresh, :first)
    granted(1)

    gone = ask(server, :refresh, :gone)
    ask(server, :refresh, :stays)
    Process.sleep(3)
    Process.unlink(gone)
    Process.exit(gone, :kill)

    assert [{:stays, _}] = granted(1)
    refute_receive {:go, :gone, _}, 100
  end

  test "a process's lane can be set, and an unnamed one is interactive" do
    task = Task.async(fn -> RateLimit.current_lane() end)
    assert Task.await(task) == :interactive

    assert RateLimit.lane(:detail, fn -> RateLimit.current_lane() end) == :detail
    assert RateLimit.current_lane() == :interactive
  end

  describe "the lane of a job" do
    defp job(worker, args), do: %Oban.Job{worker: worker, args: args}

    test "is by what it does for Discogs and MusicBrainz" do
      for worker <- ["Cantella.Discogs.Worker", "Cantella.MusicBrainz.Worker"] do
        assert Lanes.for_job(job(worker, %{"task" => "match_edition"})) == :identity
        assert Lanes.for_job(job(worker, %{"task" => "link_release"})) == :identity
        assert Lanes.for_job(job(worker, %{"task" => "discography"})) == :detail
        assert Lanes.for_job(job(worker, %{"task" => "refresh_due"})) == :refresh
      end
    end

    test "is interactive when an Editor asked, and refresh for other work" do
      assert Lanes.for_job(
               job("Cantella.Discogs.Worker", %{"task" => "match_edition", "asked" => true})
             ) == :interactive

      assert Lanes.for_job(job("Cantella.Artwork.Worker", %{"task" => "sweep"})) == :refresh
    end

    test "is set in the job's own process as it starts" do
      Task.async(fn ->
        Lanes.handle_event(
          [:oban, :job, :start],
          %{},
          %{job: job("Cantella.Discogs.Worker", %{"task" => "discography"})},
          nil
        )

        assert RateLimit.current_lane() == :detail
      end)
      |> Task.await()
    end
  end
end
