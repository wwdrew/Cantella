defmodule Cantella.Catalogue.Run do
  @moduledoc """
  What one cataloguing run remembers between files: what it has read of each
  album folder, and which Releases it has put files in. Passed to
  `Cantella.Catalogue.Placer`; every function here also takes nil, for a file
  catalogued on its own, which remembers nothing.
  """

  @enforce_keys [:table]
  defstruct [:table]

  @type t :: %__MODULE__{table: :ets.tid()}

  @doc "Calls `fun` with a new run, and forgets it afterwards."
  @spec with_run((t() -> result)) :: result when result: term()
  def with_run(fun) do
    run = %__MODULE__{table: :ets.new(__MODULE__, [:set, :private])}

    try do
      fun.(run)
    after
      :ets.delete(run.table)
    end
  end

  @doc "`fun`'s answer for `key`, asked once a run."
  def memo(nil, _key, fun), do: fun.()

  def memo(%__MODULE__{table: table}, key, fun) do
    case :ets.lookup(table, {:memo, key}) do
      [{_, value}] ->
        value

      [] ->
        value = fun.()
        :ets.insert(table, {{:memo, key}, value})
        value
    end
  end

  @doc "Notes that a file was put in this Release."
  def touch(nil, _release_id), do: :ok

  def touch(%__MODULE__{table: table}, release_id) do
    :ets.insert(table, {{:release, release_id}})
    :ok
  end

  @doc "The IDs of the Releases noted."
  def releases(%__MODULE__{table: table}) do
    table |> :ets.match({{:release, :"$1"}}) |> List.flatten() |> MapSet.new()
  end
end
