defmodule Cantella.Acquisition.Tracklists do
  @moduledoc """
  The tracklists a Download's target could have, for checking a Soulseek
  folder before it downloads (#131, decision 3), as Soularr does: the
  wanted edition's, or each edition of the wanted album that MusicBrainz
  lists (else the Discogs Master's). Each is a list of track titles,
  every disc in order.
  """

  alias Cantella.{Discogs, MusicBrainz}

  @doc "`[[title]]` for a target (`target_source`, `target_type`, `target_id`, `edition_*`), or `[]`."
  def for_target(%{target_source: source} = target) when is_binary(source) do
    cond do
      source == "musicbrainz" and target.edition_id -> musicbrainz_release(target.edition_id)
      source == "musicbrainz" -> musicbrainz_group(target.target_id)
      target.edition_id -> discogs("/releases/#{target.edition_id}")
      target.target_type == "master" -> discogs("/masters/#{target.target_id}")
      true -> discogs("/releases/#{target.target_id}")
    end
  end

  def for_target(_target), do: []

  defp musicbrainz_release(id) do
    with true <- MusicBrainz.configured?(),
         {:ok, release} <- MusicBrainz.get("/release/#{id}", inc: "recordings") do
      [titles(release)]
    else
      _ -> []
    end
  end

  defp musicbrainz_group(id) do
    with true <- MusicBrainz.configured?(),
         {:ok, %{"releases" => releases}} <-
           MusicBrainz.get("/release", "release-group": id, inc: "recordings", limit: 25) do
      releases |> Enum.map(&titles/1) |> Enum.reject(&(&1 == [])) |> Enum.uniq()
    else
      _ -> []
    end
  end

  defp titles(release) do
    for medium <- release["media"] || [], track <- medium["tracks"] || [], do: track["title"]
  end

  defp discogs(path) do
    with true <- Discogs.configured?(),
         {:ok, %{"tracklist" => tracklist}} <- Discogs.get(path) do
      titles =
        for %{"title" => title} = track <- tracklist, track["type_"] in [nil, "track"], do: title

      if titles == [], do: [], else: [titles]
    else
      _ -> []
    end
  end

  @doc """
  Why a Soulseek folder isn't one of the tracklists, or nil when it is:
  as many audio files as tracks, all one format, and each title in a
  file's name.
  """
  def problem(%{files: files}, tracklists) do
    count = length(files)
    formats = files |> Enum.map(& &1.extension) |> Enum.uniq()
    names = Enum.map(files, &(&1.name |> Path.rootname() |> words()))

    fitting = Enum.filter(tracklists, &(length(&1) == count))

    cond do
      tracklists == [] ->
        "its tracklist couldn't be checked"

      length(formats) > 1 ->
        "its files aren't all one format (#{Enum.join(formats, ", ")})"

      fitting == [] ->
        closest = tracklists |> Enum.map(&length/1) |> Enum.min_by(&abs(&1 - count))
        "#{count} files; the edition has #{closest} tracks"

      Enum.any?(fitting, &all_named?(&1, names)) ->
        nil

      true ->
        missing =
          fitting |> hd() |> Enum.find(fn title -> not Enum.any?(names, &named?(&1, title)) end)

        "no file is named like “#{missing}”"
    end
  end

  defp all_named?(titles, names),
    do: Enum.all?(titles, fn title -> Enum.any?(names, &named?(&1, title)) end)

  defp named?(name, title) do
    title = words(title)
    title != "" and String.contains?(" #{name} ", " #{title} ")
  end

  defp words(text) do
    text
    |> String.downcase()
    |> String.replace(~r/[^\p{L}\p{N}]+/u, " ")
    |> String.trim()
  end
end
