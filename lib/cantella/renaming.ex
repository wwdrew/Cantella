defmodule Cantella.Renaming do
  @moduledoc """
  Renaming a Release's files to where their Naming Pattern puts them
  (ADR-0010), only when an Editor asks. `plan/3` previews old → new paths
  per Copy, each inside its own Storage Root; an approved plan becomes a
  Rename, carried out by `RenameWorker`, and can be undone.

  Nothing is ever overwritten: a name that's taken, by a file on disk or
  by another file in the plan, is skipped. A file is only ever renamed,
  never copied and deleted, so one that would have to cross disks stays
  where it is. The Audio File keeps its identity, history and Tag
  Snapshots; only its path changes.

  Other files in a folder (artwork, cue sheets, a "Scans" folder) follow
  when all of the folder's audio goes to one new folder. Folders left
  empty, or holding only `.DS_Store` or `Thumbs.db`, are removed.
  """

  alias Cantella.Renaming.{History, Planner, Runner}

  defdelegate plan(scope, release), to: Planner
  defdelegate plan(scope, release, opts), to: Planner
  defdelegate mismatched(release), to: Planner
  defdelegate unnameable(release), to: Planner

  defdelegate create(scope, release, plan), to: Runner
  defdelegate perform(id), to: Runner
  defdelegate undo_plan(scope, rename), to: Runner
  defdelegate undo(scope, rename, plan), to: Runner
  defdelegate finish(scope, rename), to: Runner
  defdelegate recover_interrupted(started_before), to: Runner
  defdelegate renaming?(storage_root_id), to: Runner

  defdelegate attention(), to: History
  defdelegate list(scope), to: History
  defdelegate list(scope, opts), to: History
  defdelegate get!(id), to: History
  defdelegate latest(release_id), to: History
  defdelegate progress(release_id), to: History
  defdelegate subscribe(release_id), to: History
end
