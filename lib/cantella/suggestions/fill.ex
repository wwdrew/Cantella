defmodule Cantella.Suggestions.Fill do
  @moduledoc false
  # Fill empty fields where sources agree (#150).

  alias Cantella.Authorization
  alias Cantella.Accounts.Scope
  alias Cantella.Suggestions
  alias Cantella.Suggestions.Accept

  @doc """
  What "Fill empty fields where sources agree" would fill: for each
  Release, its gaps, the fields its files leave empty that no two sources
  disagree about, with the value and the sources holding it. Values the
  files already hold, and conflicts, are left for one at a time.
  `%{release, gaps}`, by title. Editors only.
  """
  def fillable(%Scope{} = scope) do
    with {:ok, waiting} <- Suggestions.waiting(scope), do: {:ok, gaps(waiting)}
  end

  @doc "The gaps among `waiting/1`'s Releases, as `fillable/1` gives them."
  def gaps(waiting) do
    for %{release: release, suggestions: suggestions} <- waiting,
        gaps = Enum.filter(suggestions, &(&1.kind == :gap)),
        gaps != [],
        do: %{release: release, gaps: gaps}
  end

  @doc """
  Fills the chosen gaps, `%{release_id => [field]}`: one Tag Change per
  Release, by the Editor, through the usual plan, noting the sources each
  value came from. Gaps no longer waiting are skipped. Returns how many
  Releases were changed.
  """
  def fill(%Scope{} = scope, wanted) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      changed =
        for {release_id, fields} <- wanted,
            {:ok, %{release: release}} <- [Cantella.Tagging.editor(scope, release_id)],
            gaps =
              Map.new(
                for(%{kind: :gap} = s <- Suggestions.for_release(release), do: {s.field, s})
              ),
            fields = Enum.filter(fields, &Map.has_key?(gaps, &1)),
            fields != [],
            edits = Accept.edits(release, fields),
            tracks = Accept.track_edits(release, fields),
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
end
