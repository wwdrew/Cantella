defmodule Cantella.StageCounts do
  @moduledoc """
  How many Releases wait at each Stage, and how many are done (ADR-0015).
  Going through every Release takes minutes on a big library, so it's
  worked out in the background and saved: the Overview shows the last
  answer and when it was taken.
  """

  import Ecto.Query

  alias Cantella.{Accounts, Activity, Authorization, Issues, Repo, Settings}
  alias Cantella.Accounts.Scope
  alias Cantella.Catalogue.Release
  alias Cantella.StageCounts.Worker

  @setting "stage_counts"
  # How long an album counts as recently finished, and how long it's remembered.
  @recent_days 7
  @kept_days 30

  @doc """
  The last count: `%{at, total, stages: %{shape: ids, tags: ids, finishing:
  ids}, finished: ids}`, or nil before the first. `finished` are Releases
  that had something left and, in the last #{@recent_days} days, no longer did.
  """
  def get do
    case Settings.get(@setting) do
      %{"at" => at, "total" => total} = saved ->
        {:ok, at, _} = DateTime.from_iso8601(at)

        %{
          at: at,
          total: total,
          stages: Map.new(Issues.stages(), &{&1, saved[Atom.to_string(&1)] || []}),
          finished: since(saved["finished"] || %{}, @recent_days) |> Map.keys()
        }

      _ ->
        nil
    end
  end

  @doc "The Releases that were waiting at a Stage, by its name as a string."
  def release_ids("finished") do
    case get() do
      nil -> []
      %{finished: ids} -> ids
    end
  end

  def release_ids(stage) do
    case {get(), Enum.find(Issues.stages(), &(Atom.to_string(&1) == stage))} do
      {%{stages: stages}, found} when found != nil -> stages[found]
      _ -> []
    end
  end

  @doc """
  Queues a count now (also done every three hours). One at a time. An
  Editor's to ask for: it goes through every Release, which a Viewer, who
  may be a guest, shouldn't be able to start.
  """
  def refresh(%Scope{} = scope) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      {:ok, _} =
        Oban.insert(Worker.new(%{}, meta: %{label: "Counting what's left on each album"}))

      :ok
    end
  end

  @doc false
  # The job's work. Counted as an Admin, who sees every kind of issue.
  def count do
    case Repo.one(
           from u in Accounts.User,
             where: u.role == :admin and is_nil(u.disabled_at),
             limit: 1
         ) do
      nil ->
        :ok

      admin ->
        ids = Repo.all(from r in Release, select: r.id)
        {:ok, entries} = Issues.by_release(Accounts.Scope.for_user(admin), ids)

        # A Release deleted meanwhile is simply not counted.
        by_stage = Enum.group_by(entries, & &1.stage, & &1.release.id)

        saved =
          Map.new(Issues.stages(), &{Atom.to_string(&1), Map.get(by_stage, &1, [])})

        Settings.put(
          @setting,
          Map.merge(saved, %{
            "at" => DateTime.to_iso8601(DateTime.utc_now()),
            "total" => length(ids),
            "finished" => finished(Settings.get(@setting), saved, ids)
          })
        )

        Activity.broadcast_change()
    end
  end

  # Release id => when it was first counted with nothing left, having had
  # something left the count before. One that needs work again is forgotten.
  defp finished(before, now, ids) do
    before = before || %{}
    waiting = fn counts -> Enum.flat_map(Issues.stages(), &(counts[Atom.to_string(&1)] || [])) end
    still = MapSet.new(waiting.(now))
    exists = MapSet.new(ids)
    at = DateTime.to_iso8601(DateTime.utc_now())

    before
    |> waiting.()
    |> Map.new(&{&1, at})
    |> then(&Map.merge(&1, since(before["finished"] || %{}, @kept_days)))
    |> Map.filter(fn {id, _} -> id in exists and id not in still end)
  end

  defp since(finished, days) do
    from = DateTime.add(DateTime.utc_now(), -days, :day)

    Map.filter(finished, fn {_id, at} ->
      {:ok, at, _} = DateTime.from_iso8601(at)
      DateTime.after?(at, from)
    end)
  end
end
