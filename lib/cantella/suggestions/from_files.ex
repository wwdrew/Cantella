defmodule Cantella.Suggestions.FromFiles do
  @moduledoc false
  # What a Release's own files show about it, offered as one more source's
  # Suggested value: that it's a vinyl rip, and the two years of a reissue
  # crammed into one date.

  # A1, B02, D3…: the side and track a record's files are often named by.
  @side ~r/^([a-h])\d{1,2}(?=[\s._-])/i
  # A cassette has sides too, so two aren't enough.
  @sides 3
  # "1994/2008": the album's year, then this pressing's.
  @two_years ~r/^\s*(\d{4})\s*[\/;]\s*(\d{4})\s*$/
  @says ~r/vinyl[\s._-]*rip|needle[\s._-]*drop|[\(\[]vinyl[\)\]]/i

  @doc """
  The media the files show, or nil: every one is named by side and track
  across three sides or more, or says in its comment or folder that it's a
  vinyl rip.
  """
  def media([]), do: nil

  def media(files) do
    if sided?(files) or Enum.all?(files, &says_vinyl?/1), do: "Vinyl"
  end

  @doc """
  The two years every file's date holds, as `%{original_date: earlier,
  date: later}`, or nil.
  """
  def years([%{fields: %{date: date}} | _] = files) when is_binary(date) do
    with true <- Enum.all?(files, &(&1.fields.date == date)),
         [_, a, b] when a != b <- Regex.run(@two_years, date) do
      [first, later] = Enum.sort([a, b])
      %{original_date: first, date: later}
    else
      _ -> nil
    end
  end

  def years(_files), do: nil

  @doc "A Postgres pattern for paths worth a look."
  def path_pattern, do: "(^|/)[a-h][0-9]{1,2}[ ._-]|vinyl|needle"

  @doc "A Postgres pattern for tags worth a look."
  def tags_pattern, do: ~S(vinyl|needle|"[0-9]{4} ?[/;] ?[0-9]{4}")

  defp sided?(files) do
    sides =
      Enum.map(files, fn %{path: path} ->
        case Regex.run(@side, Path.basename(path)) do
          [_, side] -> String.upcase(side)
          nil -> nil
        end
      end)

    Enum.all?(sides) and length(Enum.uniq(sides)) >= @sides
  end

  # Not the file's own name: one bonus track says nothing of the rest.
  defp says_vinyl?(%{path: path, fields: fields}),
    do: Regex.match?(@says, Path.dirname(path)) or Regex.match?(@says, fields.comment || "")
end
