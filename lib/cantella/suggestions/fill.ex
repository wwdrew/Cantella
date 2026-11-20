defmodule Cantella.Suggestions.Fill do
  @moduledoc false
  # Fill where sources agree (#150): empty gaps and agreed differs.

  alias Cantella.Authorization
  alias Cantella.Accounts.Scope
  alias Cantella.Suggestions
  alias Cantella.Suggestions.Accept

  @doc """
  What "Fill where sources agree" would write: for each Release, fields
  where linked sources agree with each other — either the files leave
  them empty (a gap) or hold something else (a differ). Conflicts stay
  for one at a time. `%{release, gaps}`, by title. Editors only.
  """
  def fillable(%Scope{} = scope) do
    with {:ok, waiting} <- Suggestions.waiting(scope), do: {:ok, gaps(waiting)}
  end

  @doc "The agreed gaps and differs among `waiting/1`'s Releases."
  def gaps(waiting) do
    for %{release: release, suggestions: suggestions} = entry <- waiting,
        gaps =
          Enum.filter(suggestions, &fillable_kind?/1) ++
            rolled_track_gaps(Map.get(entry, :tracks) || Suggestions.tracks_for_release(release)),
        gaps != [],
        do: %{release: release, gaps: gaps}
  end

  defp fillable_kind?(%{kind: kind}), do: kind in [:gap, :differs]

  # Track gaps and differs where sources agree: one Fill row per field.
  defp rolled_track_gaps(track_rows) do
    by_field =
      for %{track: track, changes: changes} <- track_rows,
          %{kind: kind, field: field} = change when kind in [:gap, :differs] <- changes,
          reduce: %{} do
        acc -> Map.update(acc, field, [{track.id, change}], &[{track.id, change} | &1])
      end

    for {field, pairs} <- by_field do
      sources =
        pairs
        |> Enum.flat_map(fn {_id, change} -> change.sources end)
        |> Enum.uniq()
        |> Enum.sort()

      values = pairs |> Enum.map(fn {_id, change} -> change.theirs end) |> Enum.uniq()

      theirs =
        case values do
          [one] -> one
          _ -> "#{length(pairs)} tracks"
        end

      kind =
        if Enum.any?(pairs, fn {_id, change} -> change.kind == :differs end),
          do: :differs,
          else: :gap

      %{
        field: field,
        kind: kind,
        ours: nil,
        theirs: theirs,
        sources: sources,
        options: [],
        signature: "",
        track_edits: Map.new(pairs, fn {id, change} -> {id, change.theirs} end)
      }
    end
  end

  @doc """
  Fills the chosen fields, `%{release_id => [field]}`: one Tag Change per
  Release, by the Editor, through the usual plan, noting the sources each
  value came from. Fields no longer waiting are skipped. Returns how many
  Releases were changed.
  """
  def fill(%Scope{} = scope, wanted) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      changed =
        for {release_id, fields} <- wanted,
            {:ok, %{release: release}} <- [Cantella.Tagging.editor(scope, release_id)],
            gaps =
              Map.new(
                for(
                  %{kind: kind} = s when kind in [:gap, :differs] <-
                    Suggestions.for_release(release) ++
                      rolled_track_gaps(Suggestions.tracks_for_release(release)),
                  do: {s.field, s}
                )
              ),
            fields = Enum.filter(fields, &Map.has_key?(gaps, &1)),
            fields != [],
            track_wanted = fields ++ track_wants(fields, gaps),
            edits = Accept.edits(release, fields),
            tracks = Accept.track_edits(release, track_wanted),
            {:ok, plan} = Cantella.Tagging.plan(scope, release, %{release: edits, tracks: tracks}),
            plan.files != [] or plan.unwritable != [] do
          accepted = Map.new(fields, &{to_string(&1), gaps[&1].sources})

          {:ok, _change} =
            Cantella.Tagging.create_change(scope, release, plan,
              details: %{"accepted" => accepted}
            )

          release.id
        end

      {:ok, length(changed)}
    end
  end

  defp track_wants(fields, gaps) do
    for field <- fields,
        edits = gaps[field][:track_edits],
        is_map(edits),
        track_id <- Map.keys(edits),
        do: {:track, track_id, field}
  end
end
