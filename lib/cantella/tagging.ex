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

  alias Cantella.Accounts.Scope
  alias Cantella.Catalogue.Release

  alias Cantella.Tagging.{
    Changes,
    Editor,
    Fields,
    History,
    Planner,
    TagChange,
    Unwritten,
    ValueRows
  }

  @typep recorded :: {:ok, TagChange.t()} | {:error, :unauthorized}

  @spec release_fields() :: [atom()]
  defdelegate release_fields(), to: Fields
  @spec track_fields() :: [atom()]
  defdelegate track_fields(), to: Fields
  @spec id_fields() :: [atom()]
  defdelegate id_fields(), to: Fields
  @spec fields() :: [atom()]
  defdelegate fields(), to: Fields
  @spec label(atom() | String.t()) :: String.t()
  defdelegate label(field), to: Fields
  @doc false
  @spec help(atom() | String.t()) :: String.t() | nil
  defdelegate help(field), to: Fields
  defdelegate file_values(file), to: Fields
  defdelegate tag_values(file), to: Fields
  @spec shown(atom(), term()) :: String.t() | nil
  defdelegate shown(field, value), to: Fields
  @spec same_value?(term(), term()) :: boolean()
  defdelegate same_value?(a, b), to: Fields

  defdelegate editor(scope, release_id), to: Editor
  defdelegate release_values(release), to: Editor

  defdelegate release_value_rows(release), to: ValueRows, as: :for_release
  defdelegate file_value_rows(file), to: ValueRows, as: :for_file

  defdelegate plan(scope, release, edits), to: Planner
  defdelegate plan(scope, release, edits, opts), to: Planner
  defdelegate build_entry(file, current, changed), to: Planner
  defdelegate split_writable(entries), to: Planner

  @spec create_change(Scope.t(), Release.t(), map()) :: recorded
  defdelegate create_change(scope, release, plan), to: Changes
  @spec create_change(Scope.t(), Release.t(), map(), keyword()) :: recorded
  defdelegate create_change(scope, release, plan, opts), to: Changes
  defdelegate propose_change(release, plan, opts), to: Changes
  defdelegate propose_change(scope, release, plan, opts), to: Changes
  @spec record_change(Scope.t() | nil, map(), keyword()) :: recorded
  defdelegate record_change(scope, plan, opts), to: Changes
  @spec perform_change(Ecto.UUID.t()) :: :ok
  defdelegate perform_change(id), to: Changes
  @spec resume_interrupted(DateTime.t()) :: non_neg_integer()
  defdelegate resume_interrupted(started_before), to: Changes

  defdelegate unwritten(opts), to: Unwritten
  defdelegate attention(), to: Unwritten

  @spec write_unwritten(Scope.t(), [Ecto.UUID.t()]) ::
          {:ok, non_neg_integer()} | {:error, :unauthorized}
  defdelegate write_unwritten(scope, ids), to: Unwritten
  defdelegate discard(scope, ids), to: Unwritten

  defdelegate list_changes(scope), to: History
  defdelegate list_changes(scope, opts), to: History
  @spec get_change!(Ecto.UUID.t()) :: TagChange.t()
  defdelegate get_change!(id), to: History
  @spec get_change(term()) :: TagChange.t() | nil
  defdelegate get_change(id), to: History
  @spec latest_change(Ecto.UUID.t()) :: TagChange.t() | nil
  defdelegate latest_change(release_id), to: History
  @spec subscribe(Ecto.UUID.t()) :: :ok | {:error, term()}
  defdelegate subscribe(release_id), to: History
  defdelegate broadcast_change(change), to: History
  @spec subscribe_artist(Ecto.UUID.t()) :: :ok | {:error, term()}
  defdelegate subscribe_artist(artist_id), to: History
end
