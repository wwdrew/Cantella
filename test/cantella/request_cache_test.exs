defmodule Cantella.RequestCacheTest do
  # The cache is one per app, and its ttl is app config.
  use Cantella.DataCase, async: false

  import Cantella.DiscogsFixtures

  alias Cantella.RequestCache

  setup do
    before = Application.get_env(:cantella, :request_cache)
    Application.put_env(:cantella, :request_cache, ttl_ms: 5_000, max_entries: 500)
    RequestCache.clear()

    on_exit(fn ->
      Application.put_env(:cantella, :request_cache, before)
      RequestCache.clear()
    end)
  end

  defp counted(result) do
    {:ok, counter} = Agent.start_link(fn -> 0 end)

    {fn ->
       Agent.update(counter, &(&1 + 1))
       result
     end, fn -> Agent.get(counter, & &1) end}
  end

  test "asking the same question again uses the answer" do
    {fun, count} = counted({:ok, %{"name" => "Foe"}})
    key = {:test, make_ref()}

    assert RequestCache.fetch(key, fun) == {:ok, %{"name" => "Foe"}}
    assert RequestCache.fetch(key, fun) == {:ok, %{"name" => "Foe"}}
    assert count.() == 1
  end

  test "different questions are asked separately" do
    {fun, count} = counted({:ok, 1})
    RequestCache.fetch({:test, make_ref()}, fun)
    RequestCache.fetch({:test, make_ref()}, fun)
    assert count.() == 2
  end

  test "callers asking at once share one request" do
    key = {:test, make_ref()}
    {:ok, counter} = Agent.start_link(fn -> 0 end)

    slow = fn ->
      Agent.update(counter, &(&1 + 1))
      Process.sleep(100)
      {:ok, :answer}
    end

    answers =
      for _ <- 1..8 do
        Task.async(fn -> RequestCache.fetch(key, slow) end)
      end
      |> Task.await_many()

    assert Enum.uniq(answers) == [{:ok, :answer}]
    assert Agent.get(counter, & &1) == 1
  end

  test "\"doesn't exist\" is kept, but a failure isn't" do
    {missing, missing_count} = counted({:error, :not_found})
    key = {:test, make_ref()}
    RequestCache.fetch(key, missing)
    RequestCache.fetch(key, missing)
    assert missing_count.() == 1

    {down, down_count} = counted({:error, :unavailable})
    key = {:test, make_ref()}
    RequestCache.fetch(key, down)
    RequestCache.fetch(key, down)
    assert down_count.() == 2
  end

  test "answers are only kept for the ttl" do
    Application.put_env(:cantella, :request_cache, ttl_ms: 30, max_entries: 500)
    {fun, count} = counted({:ok, 1})
    key = {:test, make_ref()}

    RequestCache.fetch(key, fun)
    Process.sleep(60)
    RequestCache.fetch(key, fun)

    assert count.() == 2
  end

  test "when the one asking dies, someone waiting asks instead" do
    key = {:test, make_ref()}
    me = self()

    leader =
      spawn(fn ->
        RequestCache.fetch(key, fn ->
          send(me, :leading)
          Process.sleep(:infinity)
        end)
      end)

    assert_receive :leading
    waiter = Task.async(fn -> RequestCache.fetch(key, fn -> {:ok, :second_try} end) end)
    Process.sleep(30)
    Process.exit(leader, :kill)

    assert Task.await(waiter) == {:ok, :second_try}
  end

  test "with no ttl every call asks" do
    Application.put_env(:cantella, :request_cache, ttl_ms: 0)
    {fun, count} = counted({:ok, 1})
    key = {:test, make_ref()}

    RequestCache.fetch(key, fun)
    RequestCache.fetch(key, fun)

    assert count.() == 2
  end

  describe "for Discogs" do
    setup do
      connect_discogs()
      me = self()

      stub_discogs(fn conn ->
        send(me, {:asked, conn.request_path})
        answer(conn)
      end)
    end

    test "an artist shared by many releases is fetched once" do
      for _ <- 1..5, do: Cantella.Discogs.API.get("/artists/272635")

      assert_received {:asked, "/artists/272635"}
      refute_received {:asked, "/artists/272635"}
    end

    test "different pages are different questions" do
      Cantella.Discogs.API.get("/artists/272635/releases", page: 1)
      Cantella.Discogs.API.get("/artists/272635/releases", page: 2)
      Cantella.Discogs.API.get("/artists/272635/releases", page: 1)

      assert_received {:asked, "/artists/272635/releases"}
      assert_received {:asked, "/artists/272635/releases"}
      refute_received {:asked, "/artists/272635/releases"}
    end
  end
end
