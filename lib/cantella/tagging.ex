defmodule Cantella.Tagging do
  @moduledoc """
  Editing embedded tags album-first (ADR-0009). An Editor edits a Release;
  `plan/3` works out, per Audio File and Copy, which fields change and what
  to tell the tag writer through each format's `Profile`; an approved plan
  becomes a Tag Change, written by `TagWriteWorker`.

  Every file is written through the spec's cycle (§6) in `Tagging.Writer`:
  check it hasn't changed since it was last read, make sure a Tag Snapshot
  of it exists, write a hidden copy, read the copy back and verify it, check
  the Audio Payload is untouched, then swap it in atomically and record the
  new Tag Snapshot. A file that fails is left exactly as it was.
  """

  alias Cantella.Tagging.{Changes, Editor, Fields, History, Planner, Unwritten, ValueRows}

  defdelegate release_fields(), to: Fields
  defdelegate track_fields(), to: Fields
  defdelegate id_fields(), to: Fields
  defdelegate fields(), to: Fields
  defdelegate label(field), to: Fields
  @doc false
  defdelegate help(field), to: Fields
  defdelegate file_values(file), to: Fields
  defdelegate tag_values(file), to: Fields
  defdelegate shown(field, value), to: Fields
  defdelegate same_value?(a, b), to: Fields

  defdelegate editor(scope, release_id), to: Editor
  defdelegate release_values(release), to: Editor

  defdelegate release_value_rows(release), to: ValueRows, as: :for_release
  defdelegate file_value_rows(file), to: ValueRows, as: :for_file

  defdelegate plan(scope, release, edits), to: Planner
  defdelegate plan(scope, release, edits, opts), to: Planner
  defdelegate build_entry(file, current, changed), to: Planner
  defdelegate split_writable(entries), to: Planner

  defdelegate create_change(scope, release, plan), to: Changes
  defdelegate create_change(scope, release, plan, opts), to: Changes
  defdelegate propose_change(release, plan, opts), to: Changes
  defdelegate propose_change(scope, release, plan, opts), to: Changes
  defdelegate record_change(scope, plan, opts), to: Changes
  defdelegate perform_change(id), to: Changes
  defdelegate resume_interrupted(started_before), to: Changes

  defdelegate unwritten(opts), to: Unwritten
  defdelegate attention(), to: Unwritten
  defdelegate write_unwritten(scope, ids), to: Unwritten
  defdelegate discard(scope, ids), to: Unwritten

  defdelegate list_changes(scope), to: History
  defdelegate list_changes(scope, opts), to: History
  defdelegate get_change!(id), to: History
  defdelegate get_change(id), to: History
  defdelegate latest_change(release_id), to: History
  defdelegate subscribe(release_id), to: History
  defdelegate broadcast_change(change), to: History
  defdelegate subscribe_artist(artist_id), to: History
end
