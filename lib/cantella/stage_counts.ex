defmodule Cantella.StageCounts do
  @moduledoc """
  How many Releases wait at each Stage, and how many are done (ADR-0015).
  Going through every Release takes minutes on a big library, so it's
  worked out in the background and saved: the Overview shows the last
  answer and when it was taken.
  """

  import Ecto.Query

  alias Cantella.{Accounts, Activity, Issues, Repo, Settings}
  alias Cantella.Catalogue.Release
  alias Cantella.StageCounts.Worker

  @setting "stage_counts"

  @doc """
  The last count: `%{at, total, stages: %{shape: ids, tags: ids, finishing:
  ids}}`, or nil before the first.
  """
  def get do
    case Settings.get(@setting) do
      %{"at" => at, "total" => total} = saved ->
        {:ok, at, _} = DateTime.from_iso8601(at)

        %{
          at: at,
          total: total,
          stages: Map.new(Issues.stages(), &{&1, saved[Atom.to_string(&1)] || []})
        }

      _ ->
        nil
    end
  end

  @doc "The Releases that were waiting at a Stage, by its name as a string."
  def release_ids(stage) do
    case {get(), Enum.find(Issues.stages(), &(Atom.to_string(&1) == stage))} do
      {%{stages: stages}, found} when found != nil -> stages[found]
      _ -> []
    end
  end

  @doc "Queues a count now (also done every three hours). One at a time."
  def refresh do
    {:ok, _} =
      Oban.insert(Worker.new(%{}, meta: %{label: "Counting what's left on each album"}))

    :ok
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
            "total" => length(ids)
          })
        )

        Activity.broadcast_change()
    end
  end
end
