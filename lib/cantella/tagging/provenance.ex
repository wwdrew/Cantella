defmodule Cantella.Tagging.Provenance do
  @moduledoc """
  Where a field's value came from (#150, spec §5 Metadata provenance),
  read from Tag History: a field's provenance is the latest Tag Change
  that set it in a file. A field no Tag Change has touched is as it was
  read from the files' tags.

  Each entry is `%{kind, sources, user, at, previous, change_id}`, where
  `kind` is `:accepted` (a Suggested value, `sources` naming where from),
  `:edited`, `:outside` (another tool), `:import`, `:move` or `:restored`
  (an undo, revert or restore).
  """

  import Ecto.Query

  alias Cantella.Repo
  alias Cantella.Library.AudioFile
  alias Cantella.Tagging.{TagChange, TagChangeFile}

  @doc "The provenance of every field Tag History set, for each file: `%{file_id => %{field => entry}}`."
  def for_files([]), do: %{}

  def for_files(file_ids) do
    Repo.all(
      from cf in TagChangeFile,
        join: c in TagChange,
        on: c.id == cf.tag_change_id,
        join: f in AudioFile,
        on: f.id == cf.audio_file_id,
        left_join: u in assoc(c, :user),
        where: cf.audio_file_id in ^file_ids and cf.status != :discarded,
        order_by: [desc: c.inserted_at, desc: c.id],
        select: {cf.audio_file_id, f.track_id, cf.fields, c, u}
    )
    |> Enum.reduce(%{}, fn {file_id, track_id, fields, change, user}, acc ->
      Enum.reduce(fields || %{}, acc, fn {field, %{"old" => old}}, acc ->
        if get_in(acc, [file_id, field]) do
          acc
        else
          entry = %{
            kind: kind(change, track_id, field),
            sources: sources(change, track_id, field),
            user: user,
            at: change.inserted_at,
            previous: old,
            change_id: change.id
          }

          Map.update(acc, file_id, %{field => entry}, &Map.put(&1, field, entry))
        end
      end)
    end)
  end

  @doc """
  For a Release-wide field, the latest entry among its files: `%{field =>
  entry}`.
  """
  def latest(by_file) do
    by_file
    |> Map.values()
    |> Enum.reduce(%{}, fn fields, acc ->
      Map.merge(acc, fields, fn _field, a, b ->
        if DateTime.compare(b.at, a.at) == :gt, do: b, else: a
      end)
    end)
  end

  defp kind(%TagChange{kind: :release_edit} = change, track_id, field),
    do: if(sources(change, track_id, field), do: :accepted, else: :edited)

  defp kind(%TagChange{kind: :artist_edit}, _track_id, _field), do: :edited
  defp kind(%TagChange{kind: :outside_edit}, _track_id, _field), do: :outside
  defp kind(%TagChange{kind: :import}, _track_id, _field), do: :import
  defp kind(%TagChange{kind: kind}, _track_id, _field) when kind in [:move, :add_files], do: :move
  defp kind(%TagChange{kind: kind}, _, _) when kind in [:undo, :revert, :restore], do: :restored
  defp kind(%TagChange{}, _track_id, _field), do: :edited

  defp sources(%TagChange{details: %{"accepted" => accepted}}, track_id, field),
    do: accepted["#{track_id}:#{field}"] || accepted[field]

  defp sources(_change, _track_id, _field), do: nil
end
