defmodule Cantella.Issues do
  @moduledoc """
  What needs fixing, Release by Release: for an Artist (the Releases
  they're album artist of), an album (a Release Group's editions), or one
  Release. Each Release with something wrong comes with its own fields
  that need a fix (`Tagging.BulkFields`, fixed in place) and its other
  problems: the same ones its page's chips show. Releases with nothing
  wrong are left out.

  Problems only an Editor can act on (track suggestions, linking an
  edition, grouping) are left out for Viewers, as the chips are.
  """

  import Ecto.Query

  alias Cantella.{Authorization, Catalogue, Repo}
  alias Cantella.Accounts.Scope
  alias Cantella.Catalogue.Release
  alias Cantella.Tagging.BulkFields

  # Order shown, and how each is put.
  @kinds [
    damaged: "files in its folder that can't be read: damaged or cut short",
    disc_image: "disc ripped as one file, which its cue sheet can split into tracks",
    waiting_tags: "tag changes waiting to be written",
    locked_changed: "locked values the files no longer match",
    track_tags: "track tags MusicBrainz or Discogs would fill or change",
    file_names: "files not named by the Naming Pattern",
    unnameable: "files that can't be named yet: no track number in their tags",
    replaygain: "ReplayGain sets missing or out of date",
    artwork: "artwork problems",
    rips: "rip check problems",
    link_conflicts: "links that disagree with the tags or the rip log",
    unlinked: "sources not linked yet",
    grouping: "other Releases that may be the same album"
  ]

  @editor_only [:disc_image, :track_tags, :unlinked, :grouping]

  @doc "The kinds, in the order shown, with how each is put."
  def kinds, do: @kinds

  @doc "The Releases an Artist is album artist of."
  def artist_release_ids(artist_id),
    do: Repo.all(from r in Release, where: r.artist_id == ^artist_id, select: r.id)

  @doc "A Release Group's editions."
  def album_release_ids(release_group_id),
    do: Repo.all(from r in Release, where: r.release_group_id == ^release_group_id, select: r.id)

  @doc """
  Each Release with something wrong: `[%{release, fields, problems}]`,
  earliest first. `fields` are `BulkFields` rows needing a fix (or being
  written); `problems` are `[%{kind, count, text}]` in `kinds/0` order.
  """
  def by_release(%Scope{} = scope, release_ids) do
    with :ok <- Authorization.authorize(scope, :view_library) do
      editor? = Authorization.can?(scope, :edit_library)

      entries =
        for id <- release_ids,
            {:ok, release} <- [Catalogue.get_release(scope, id)],
            {:ok, rows} <- [BulkFields.read(scope, {:release, id})],
            fields = Enum.filter(rows, &(&1.needs_fix? or &1.writing)),
            problems =
              for(
                {kind, count} <- counts(release),
                count > 0,
                editor? or kind not in @editor_only,
                do: %{kind: kind, count: count, text: Keyword.fetch!(@kinds, kind)}
              ),
            fields != [] or problems != [],
            do: %{release: release, fields: fields, problems: problems}

      {:ok, Enum.sort_by(entries, &{&1.release.year || 9999, &1.release.title})}
    end
  end

  @doc "How many things to fix across the entries."
  def total(entries) do
    entries
    |> Enum.map(fn e -> length(e.fields) + (e.problems |> Enum.map(& &1.count) |> Enum.sum()) end)
    |> Enum.sum()
  end

  # One Release's count for each kind, through the same functions its
  # page uses, so these and the chips always agree.
  defp counts(%Release{} = release) do
    id = release.id

    track_suggestions =
      release
      |> Cantella.Suggestions.tracks_for_release()
      |> Enum.flat_map(& &1.changes)
      |> Enum.count(&(&1.kind in [:gap, :differs]))

    [
      damaged: length(Cantella.Library.Attention.damaged_beside(id)),
      disc_image: if(Cantella.Splitting.for_release(release) == :none, do: 0, else: 1),
      waiting_tags: length(Cantella.Tagging.unwritten(release_id: id)),
      locked_changed:
        release |> Cantella.Tagging.release_value_rows() |> Enum.count(&(&1.changed != nil)),
      track_tags: track_suggestions,
      file_names: Cantella.Renaming.mismatched(release),
      unnameable: Cantella.Renaming.unnameable(release),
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
  # One cover to fix, however many ways it falls short (a folder-only
  # cover that's also small is one issue, as the page's chip says).
  defp artwork(row), do: if(row.problems == [] and row.warnings == [], do: 0, else: 1)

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

  # How many connected sources have no link to the Release. Knowing the
  # album from either source is enough to fill in the gaps, so an album or
  # master link means none; a conflict is settled in its own line.
  defp unlinked(id) do
    if Cantella.MusicBrainz.Albums.linked(id) || Cantella.Discogs.Masters.linked(id) do
      0
    else
      Enum.count(
        [
          Cantella.Discogs.configured?() and is_nil(Cantella.Discogs.linked("release", id)) and
            is_nil(Cantella.Discogs.conflict("release", id)),
          Cantella.MusicBrainz.configured?() and
            is_nil(Cantella.MusicBrainz.linked("release", id)) and
            is_nil(Cantella.MusicBrainz.conflict("release", id))
        ],
        & &1
      )
    end
  end
end
