defmodule Cantella.WorkerSettingsTest do
  use ExUnit.Case, async: true

  # Oban only treats jobs as duplicates for `period` seconds (60 by default),
  # so a catch-up pass could queue copies of work that's still waiting. A
  # worker that's unique at all must be so for as long as the job waits.
  @short_on_purpose [Cantella.Acquisition.Worker]

  test "the check sees the workers" do
    assert length(workers()) > 8
  end

  test "unique workers treat waiting jobs as duplicates for as long as they wait" do
    short =
      for module <- workers(),
          module not in @short_on_purpose,
          unique = module.__opts__()[:unique],
          unique[:period] != :infinity,
          do: module

    assert short == [], "set `period: :infinity` on #{inspect(short)}"
  end

  test "the database pool is bigger than the queues can use at once" do
    queues = Application.fetch_env!(:cantella, Oban)[:queues] |> Keyword.values() |> Enum.sum()
    runtime = File.read!("config/runtime.exs")
    [_, pool] = Regex.run(~r/"POOL_SIZE"\) \|\| "(\d+)"/, runtime)

    assert String.to_integer(pool) > queues, "pages would wait behind background jobs"
  end

  defp workers do
    Application.spec(:cantella, :modules)
    |> Enum.filter(fn module ->
      Code.ensure_loaded?(module) and function_exported?(module, :__opts__, 0) and
        Oban.Worker in List.wrap(module.module_info(:attributes)[:behaviour])
    end)
  end
end
