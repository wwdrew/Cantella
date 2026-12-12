defmodule Cantella.Tagging.Pending do
  @moduledoc """
  Edits an Audio File doesn't have in its tags yet: Tag Changes waiting to
  be written, held as Unwritten Tag Changes, or in conflict with an edit
  made elsewhere (ADR-0009). The catalogue and the editor see a file's tags
  with these applied, so an edit stands even before it reaches the file.
  """

  import Ecto.Query

  alias Cantella.Repo
  alias Cantella.Tagging.TagChangeFile

  @waiting [:pending, :unwritten, :conflict]

  @doc "The waiting edits for an Audio File, oldest first, merged: field => value."
  def edits(nil), do: %{}

  def edits(file_id) do
    case Process.get(:pending_edits) do
      %{} = cached -> Map.get(cached, file_id, %{})
      nil -> [file_id] |> edits_by_file() |> Map.get(file_id, %{})
    end
  end

  @doc "Waiting edits for the given Audio Files (or all of them): file_id => edits."
  def edits_by_file(file_ids \\ :all) do
    query =
      from f in TagChangeFile,
        where: f.status in ^@waiting,
        order_by: f.inserted_at,
        select: {f.audio_file_id, f.changes}

    query =
      case file_ids do
        :all -> query
        %Ecto.Query{} = ids -> where(query, [f], f.audio_file_id in subquery(ids))
        ids -> where(query, [f], f.audio_file_id in ^ids)
      end

    query
    |> Repo.all()
    |> Enum.reduce(%{}, fn {file_id, changes}, acc ->
      Map.update(acc, file_id, decode(changes), &Map.merge(&1, decode(changes)))
    end)
  end

  @doc """
  Runs `fun` with the waiting edits of every file (or those `file_ids`
  names, as a list or a query) loaded once, before anything `fun` reads.
  So a file written meanwhile never looks as it did before the edit: it
  either still has the edit waiting here, or its new tags are read.
  """
  def preloaded(file_ids \\ :all, fun) do
    outer = Process.put(:pending_edits, edits_by_file(file_ids))

    try do
      fun.()
    after
      if outer,
        do: Process.put(:pending_edits, outer),
        else: Process.delete(:pending_edits)
    end
  end

  @doc """
  An edit made elsewhere reached a file with an Unwritten Tag Change:
  Cantella doesn't guess which wins, so the change waits for an Editor.
  """
  def conflict!(file_id) do
    Repo.update_all(
      from(f in TagChangeFile, where: f.audio_file_id == ^file_id and f.status == :unwritten),
      set: [
        status: :conflict,
        error: "Its tags were changed outside Cantella while this change was waiting",
        updated_at: DateTime.utc_now()
      ]
    )
  end

  @doc "A change as stored: tuples become lists."
  def encode(changes) do
    Map.new(changes, fn
      {field, {n, total}} -> {to_string(field), [n, total]}
      {field, value} -> {to_string(field), value}
    end)
  end

  @doc "A change as stored, back to field atoms and tuples."
  def decode(changes) do
    Map.new(changes, fn
      {field, [n, total]} when field in ["track", "disc"] ->
        {String.to_existing_atom(field), {n, total}}

      {field, value} ->
        {String.to_existing_atom(field), value}
    end)
  end
end
