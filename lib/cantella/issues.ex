defmodule Cantella.Issues do
  @moduledoc """
  What needs fixing across a set of Releases, kind by kind: the same
  problems a Release page's chips show, gathered for an Artist (the
  Releases they're album artist of), an album (a Release Group's
  editions), or one Release. Each kind lists the Releases it's on, so a
  bulk fix can act on all of them and drilling down narrows the list.

  Kinds an Editor alone can act on (suggested values, grouping, linking
  an edition) are left out for Viewers, as the chips are.
  """

  import Ecto.Query

  alias Cantella.{Authorization, Catalogue, Repo}
  alias Cantella.Accounts.Scope
  alias Cantella.Catalogue.Release

  # Order shown, and what each kind means.
  @kinds [
    waiting_tags: {:tags, "Waiting tag changes", "Edits not yet written to the files."},
    tag_gaps: {:tags, "Empty fields the sources can fill", "From MusicBrainz and Discogs."},
    tag_differences:
      {:tags, "Tags that differ from the sources",
       "Your value and MusicBrainz or Discogs disagree."},
    locked_changed:
      {:tags, "Locked values that changed", "Kept by a lock, but the files now say otherwise."},
    file_names: {:file_names, "File names", "Files whose path doesn't match the Naming Pattern."},
    replaygain: {:replaygain, "ReplayGain", "Missing, or out of date with what was measured."},
    artwork: {:artwork, "Artwork", "Cover problems or warnings."},
    rips: {:rips, "Rip checks", "Rip log problems, or files that don't match their log."},
    link_conflicts:
      {:links, "Link conflicts", "The tags and the saved Discogs or MusicBrainz link disagree."},
    unlinked: {:links, "Editions to link", "Not linked to a Discogs or MusicBrainz release."},
    grouping:
      {:links, "Same album?", "Linked sources say this and another Release are one album."}
  ]

  @editor_only [:tag_gaps, :tag_differences, :unlinked, :grouping]

  @doc "The kinds, in the order shown: `[{kind, {group, title, detail}}]`."
  def kinds, do: @kinds

  @doc "The Releases an Artist is album artist of."
  def artist_release_ids(artist_id),
    do: Repo.all(from r in Release, where: r.artist_id == ^artist_id, select: r.id)

  @doc "A Release Group's editions."
  def album_release_ids(release_group_id),
    do: Repo.all(from r in Release, where: r.release_group_id == ^release_group_id, select: r.id)

  @doc """
  Each kind with something to fix across the Releases: `[%{kind, group,
  title, detail, count, releases: [%{release, count}]}]`, in `kinds/0`
  order. `count` is the kind's items: fields, files or Releases.
  """
  def for_releases(%Scope{} = scope, release_ids) do
    with :ok <- Authorization.authorize(scope, :view_library) do
      editor? = Authorization.can?(scope, :edit_library)

      found =
        for id <- release_ids,
            {:ok, release} <- [Catalogue.get_release(scope, id)],
            {kind, count} <- for_release(release),
            count > 0,
            editor? or kind not in @editor_only,
            do: {kind, %{release: release, count: count}}

      by_kind = Enum.group_by(found, &elem(&1, 0), &elem(&1, 1))

      {:ok,
       for {kind, {group, title, detail}} <- @kinds,
           rows = Map.get(by_kind, kind, []),
           rows != [] do
         rows = Enum.sort_by(rows, &{&1.release.year || 9999, &1.release.title})

         %{
           kind: kind,
           group: group,
           title: title,
           detail: detail,
           count: rows |> Enum.map(& &1.count) |> Enum.sum(),
           releases: rows
         }
       end}
    end
  end

  @doc "How many things to fix in all: the sum of the kinds' counts."
  def total(issues), do: issues |> Enum.map(& &1.count) |> Enum.sum()

  # One Release's count for each kind, through the same functions its
  # page uses, so the lists and the chips always agree.
  defp for_release(%Release{} = release) do
    id = release.id
    # Track suggestions come per Track, each with its `changes`.
    suggested =
      Cantella.Suggestions.for_release(release) ++
        Enum.flat_map(Cantella.Suggestions.tracks_for_release(release), & &1.changes)

    [
      waiting_tags: length(Cantella.Tagging.unwritten(release_id: id)),
      tag_gaps: Enum.count(suggested, &(&1.kind == :gap)),
      tag_differences: Enum.count(suggested, &(&1.kind == :differs)),
      locked_changed:
        release |> Cantella.Tagging.release_value_rows() |> Enum.count(&(&1.changed != nil)),
      file_names: Cantella.Renaming.mismatched(release),
      replaygain:
        id
        |> Cantella.ReplayGain.compared()
        |> Enum.count(&(&1.status in [:missing, :outdated])),
      artwork: artwork(Cantella.Artwork.for_release(id)),
      rips: rips(id),
      link_conflicts: link_conflicts(id),
      unlinked: unlinked(id),
      grouping: length(Cantella.Suggestions.grouping(release_id: id))
    ]
  end

  defp artwork(nil), do: 0
  defp artwork(row), do: length(row.problems) + length(row.warnings)

  defp rips(id) do
    logs = Cantella.RipLogs.for_release(id)

    mismatches =
      Enum.count(Cantella.RipLogs.verifications(id), fn {_, v} -> v.verdict == :mismatch end)

    Enum.count(logs, &(&1.problems not in [nil, []])) + mismatches
  end

  defp link_conflicts(id) do
    Enum.count(
      [Cantella.Discogs.conflict("release", id), Cantella.MusicBrainz.conflict("release", id)],
      & &1
    )
  end

  defp unlinked(id) do
    Enum.count(
      [
        Cantella.Discogs.configured?() and is_nil(Cantella.Discogs.linked("release", id)) and
          is_nil(Cantella.Discogs.conflict("release", id)),
        Cantella.MusicBrainz.configured?() and is_nil(Cantella.MusicBrainz.linked("release", id)) and
          is_nil(Cantella.MusicBrainz.conflict("release", id))
      ],
      & &1
    )
  end
end
