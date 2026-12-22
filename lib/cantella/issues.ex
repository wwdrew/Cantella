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

  # Order shown, stage by stage, and how each is put.
  @kinds [
    damaged: "files in its folder that can't be read: damaged or cut short",
    missing_tracks: "tracks its edition lists that aren't in your files",
    disc_image: "disc ripped as one file, which its cue sheet can split into tracks",
    grouping: "other Releases that may be the same album",
    compilation: "compilation split into one album per artist",
    rips: "rip check problems",
    duplicates: "files holding a track that's already here in the same format and quality",
    unlinked: "not linked to MusicBrainz or Discogs yet",
    link_conflicts: "links that disagree with the tags or the rip log",
    title_clash: "tracks whose title tag and file name name different songs",
    track_tags: "track tags MusicBrainz or Discogs would fill or change",
    locked_changed: "locked values the files no longer match",
    waiting_tags: "tag changes waiting to be written",
    file_names: "files not named by the Naming Pattern",
    unnameable: "files that can't be named yet: no track number in their tags",
    artwork: "artwork problems",
    replaygain: "ReplayGain sets missing or out of date"
  ]

  # The Stages a Release is finished in, in order (ADR-0015): the right
  # files, grouped and checked; then their tags; then what's built from
  # the tags. A later Stage's issues wait for the earlier ones.
  @stages [
    shape: [:compilation, :damaged, :missing_tracks, :disc_image, :grouping, :duplicates, :rips],
    tags: [:unlinked, :link_conflicts, :title_clash, :track_tags, :locked_changed, :waiting_tags],
    finishing: [:file_names, :unnameable, :artwork, :replaygain]
  ]

  @doc "The Stages, in order: `:shape`, `:tags`, `:finishing`."
  def stages, do: Keyword.keys(@stages)

  @doc "The Stage a kind of issue belongs to. Fields to fix are Tags."
  def stage(kind),
    do: Enum.find_value(@stages, :tags, fn {stage, kinds} -> kind in kinds && stage end)

  @doc "A Stage's name, as the page shows it."
  def stage_name(:shape), do: "Files"
  def stage_name(:tags), do: "Tags"
  def stage_name(:finishing), do: "Finishing"

  @editor_only [:disc_image, :track_tags, :unlinked, :grouping, :compilation]

  @doc "The kinds, in the order shown, with how each is put."
  def kinds, do: @kinds

  @doc "The Releases an Artist is album artist of."
  def artist_release_ids(artist_id),
    do: Repo.all(from r in Release, where: r.artist_id == ^artist_id, select: r.id)

  @doc "A Release Group's editions."
  def album_release_ids(release_group_id),
    do: Repo.all(from r in Release, where: r.release_group_id == ^release_group_id, select: r.id)

  @doc """
  Each Release with something wrong: `[%{release, fields, problems,
  stage}]`, earliest first. `fields` are `BulkFields` rows needing a fix
  (or being written); `problems` are `[%{kind, count, text, stage,
  waits_for}]` in `kinds/0` order. `stage` is the first Stage with
  something to do; a problem in a later one `waits_for` it.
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
            do: staged(%{release: release, fields: fields, problems: problems})

      {:ok, Enum.sort_by(entries, &{&1.release.year || 9999, &1.release.title})}
    end
  end

  defp staged(%{fields: fields, problems: problems} = entry) do
    busy =
      MapSet.new(Enum.map(problems, &stage(&1.kind)) ++ if(fields != [], do: [:tags], else: []))

    current = Enum.find(stages(), &MapSet.member?(busy, &1))
    order = Map.new(Enum.with_index(stages()))

    problems =
      for p <- problems do
        stage = stage(p.kind)
        Map.merge(p, %{stage: stage, waits_for: if(order[stage] > order[current], do: current)})
      end

    Map.merge(entry, %{problems: problems, stage: current})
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
      compilation: if(Cantella.Tagging.Compilation.detect(id), do: 1, else: 0),
      damaged: length(Cantella.Library.Attention.damaged_beside(id)),
      missing_tracks: length(Cantella.Catalogue.MissingTracks.for_release(id)),
      disc_image: if(Cantella.Splitting.for_release(release) == :none, do: 0, else: 1),
      waiting_tags: length(Cantella.Tagging.unwritten(release_id: id)),
      locked_changed:
        release |> Cantella.Tagging.release_value_rows() |> Enum.count(&(&1.changed != nil)),
      track_tags: track_suggestions,
      title_clash: length(Cantella.Catalogue.TitleClash.for_release(id)),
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
      grouping: length(Cantella.Suggestions.grouping(release_id: id)),
      duplicates: length(Cantella.Library.Attention.duplicates_of(id))
    ]
  end

  defp artwork(nil), do: 0
  defp artwork(%{kept: true}), do: 0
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

  defp boxed_and_matched?(id) do
    case Repo.get(Release, id) do
      nil -> false
      release -> Cantella.BoxSets.matched?(release)
    end
  end

  # 1 when no connected source has the Release at all: one source is
  # enough, since it fills the tags and the other only fills gaps
  # (ADR-0015). An edition or an album link counts; a conflict is settled
  # in its own line.
  defp unlinked(id) do
    configured? = Cantella.Discogs.configured?() or Cantella.MusicBrainz.configured?()

    linked? =
      Cantella.Discogs.linked("release", id) || Cantella.Discogs.conflict("release", id) ||
        Cantella.MusicBrainz.linked("release", id) ||
        Cantella.MusicBrainz.conflict("release", id) ||
        Cantella.MusicBrainz.Albums.linked(id) || Cantella.Discogs.Masters.linked(id)

    if configured? and !linked? and not boxed_and_matched?(id), do: 1, else: 0
  end
end
