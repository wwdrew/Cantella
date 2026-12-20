defmodule Cantella.Catalogue.DiscNames do
  @moduledoc """
  The name a disc of a Release goes by, read from its files' tags: a disc
  subtitle, or else an album name that differs from the Release's own
  (a bonus disc tagged "Absolute Respect" in "Absolute Dissent"). Nil when
  the disc has no name of its own. Read only; nothing is stored.
  """
  alias Cantella.Catalogue.{Names, TagFields}

  @doc "The disc's name for `tracks` (one disc's tracks, files loaded)."
  def of(release_title, tracks) do
    fields =
      for track <- tracks,
          file <- track.audio_files,
          do: TagFields.extract(file.tags || %{})

    own = Names.key(Names.peel_album(release_title))

    commonest(Enum.map(fields, & &1.discsubtitle)) ||
      fields
      |> Enum.map(& &1.album)
      |> Enum.reject(&(Names.key(Names.peel_album(&1)) == own))
      |> commonest()
  end

  defp commonest(values) do
    values
    |> Enum.reject(&(is_nil(&1) or String.trim(&1) == ""))
    |> Enum.frequencies()
    |> Enum.max_by(&elem(&1, 1), fn -> nil end)
    |> case do
      {name, _} -> name
      nil -> nil
    end
  end
end
