defmodule SongOrbit.GatedStorageCheck do
  @moduledoc """
  Test stand-in for `SongOrbit.Library.StorageCheck`, so a test can decide
  when a folder check finishes. Checks run straight through unless a test
  holds the gate for that path:

      GatedStorageCheck.hold(path)
      # ... page loads, its check for `path` is now waiting ...
      checker = GatedStorageCheck.await_check(path)
      # ... do something before the check finishes ...
      GatedStorageCheck.release(checker)

  Gates are per path, so async tests using their own tmp dirs don't clash.
  """

  @table __MODULE__

  def setup, do: :ets.new(@table, [:named_table, :public, :set])

  def hold(path), do: :ets.insert(@table, {path, self()})

  def await_check(path) do
    receive do
      {:checking, ^path, checker} -> checker
    after
      2_000 -> raise "no folder check started for #{path}"
    end
  end

  def release(checker), do: send(checker, :release)

  def check(path) do
    case :ets.lookup(@table, path) do
      [{^path, test}] ->
        send(test, {:checking, path, self()})

        receive do
          :release -> :ok
        after
          5_000 -> :ok
        end

      [] ->
        :ok
    end

    SongOrbit.Library.StorageCheck.check(path)
  end
end
