defmodule CantellaWeb.Catalogue.ReleaseToFix do
  @moduledoc """
  A Release page's list of what to fix, in the order to do it: files
  first, then tags, then what's built from the tags (ADR-0015). The page
  shows one fix at a time.

  What the page already knows is listed as it opens; the rest (from
  `Cantella.Issues`) joins when it has been looked for.
  """

  alias Cantella.Issues

  # Kinds the page knows about for itself, or covers with another item.
  @from_page [
    :track_tags,
    :unlinked,
    :grouping,
    :link_conflicts,
    :waiting_tags,
    :file_names,
    :unnameable,
    :artwork,
    :replaygain
  ]

  @doc """
  `facts`: `:entry` (the Release's `Issues` entry, or nil), and what the
  page knows: `:can_edit`, `:needs_link`, `:albums`, `:suggestions` (a
  count), `:suggested` (the fields they cover), `:grouping`, `:conflicts`,
  `:unwritten`, `:mismatched`, `:unnameable`, `:artwork`, `:replaygain`.
  """
  def items(facts) do
    %{entry: entry, can_edit: can_edit} = facts
    problems = (entry && entry.problems) || []
    other = Enum.reject(problems, &(&1.kind in @from_page))
    {shape, later} = Enum.split_with(other, &(Issues.stage(&1.kind) == :shape))
    fields = fields(entry, facts.suggested)

    Enum.map(shape, &problem/1) ++
      List.wrap(
        if(can_edit and facts.grouping > 0, do: item(:grouping, "Same album?", facts.grouping))
      ) ++
      link(facts) ++
      suggestions(facts) ++
      field_item(fields) ++
      List.wrap(if(facts.conflicts > 0, do: item(:link_conflicts, "Two different links"))) ++
      Enum.map(later, &problem/1) ++
      from_counts(facts)
  end

  @doc "The fields to settle that no suggestion already covers."
  def fields(nil, _suggested), do: []
  def fields(entry, suggested), do: Enum.reject(entry.fields, &(&1.field in suggested))

  defp link(%{can_edit: false}), do: []

  defp link(%{albums: [_ | _] = albums}) do
    [
      item(:album, "Which album is this?", nil, :tags, album_sentence(albums))
    ]
  end

  defp link(%{needs_link: true} = facts) do
    sentence =
      "Tell Cantella which album this is on MusicBrainz or Discogs. Until it knows, it can't fill in the missing tags."

    # Track numbers come from a source too: without them, no renaming.
    unnamed =
      if facts.unnameable > 0 and facts.suggestions == 0,
        do:
          " #{facts.unnameable} files can't be named yet because they have no track number in their tags.",
        else: ""

    [item(:unlinked, "Link the album", nil, :tags, sentence <> unnamed)]
  end

  defp link(_), do: []

  defp album_sentence([album]),
    do:
      "Cantella thinks this is “#{album.facts["album"]}” on MusicBrainz. Confirm it, and Cantella can fill in the missing tags."

  defp album_sentence(albums),
    do:
      "Cantella found #{length(albums)} albums on MusicBrainz that this could be. Pick yours, and it can fill in the missing tags."

  defp suggestions(%{can_edit: true, suggestions: n} = facts) when n > 0 do
    sentence =
      if facts.unnameable > 0,
        do:
          "#{facts.unnameable} files can't be named yet because they have no track number in their tags. The suggestions below include the track numbers: tick them and write them.",
        else: "Tick the values you want, then preview and write them to the files."

    [item(:suggestions, "Tags to review", n, :tags, sentence)]
  end

  defp suggestions(_), do: []

  defp field_item([]), do: []

  defp field_item([row]),
    do: [
      item(
        :fields,
        String.capitalize(row.label),
        nil,
        :tags,
        "Choose what every file should say."
      )
    ]

  defp field_item(rows),
    do: [
      item(
        :fields,
        "Tags that don't agree",
        length(rows),
        :tags,
        "Choose what every file should say."
      )
    ]

  defp from_counts(facts) do
    [
      {facts.unwritten, :waiting_tags, "Unsaved tag changes",
       "Tag changes are waiting to be saved to the files."},
      {facts.mismatched, :file_names, "File names",
       "#{facts.mismatched} file names don't match your Naming Pattern."},
      {facts.unnameable, :unnameable, "Can't be named yet",
       "#{facts.unnameable} files can't be named yet: there's no track number in their tags."},
      {facts.artwork, :artwork, "Cover art", "Choose the cover for the files and the folder."},
      {facts.replaygain, :replaygain, "ReplayGain",
       "ReplayGain is missing or out of date for these files."}
    ]
    |> Enum.filter(&(elem(&1, 0) > 0))
    |> Enum.map(fn {count, key, label, sentence} ->
      item(key, label, if(key == :artwork, do: nil, else: count), Issues.stage(key), sentence)
    end)
  end

  defp problem(%{kind: :compilation}),
    do: item(:compilation, label(:compilation))

  defp problem(%{kind: kind, count: count, text: text}),
    do: item(kind, label(kind), count, Issues.stage(kind), "#{count} #{text}.")

  defp item(key, label, count \\ nil, stage \\ nil, sentence \\ nil) do
    stage = stage || Issues.stage(key)

    %{
      key: key,
      label: label,
      count: count,
      stage: stage,
      sentence: sentence
    }
  end

  defp label(:compilation), do: "One compilation?"
  defp label(:damaged), do: "Damaged files"
  defp label(:missing_tracks), do: "Missing tracks"
  defp label(:disc_image), do: "Split the disc image"
  defp label(:rips), do: "Rip check"
  defp label(:duplicates), do: "Duplicate files"
  defp label(:locked_changed), do: "Locked values changed"
  defp label(kind), do: kind |> to_string() |> String.replace("_", " ") |> String.capitalize()
end
