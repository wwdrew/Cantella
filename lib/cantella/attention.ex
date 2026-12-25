defmodule Cantella.Attention do
  @moduledoc """
  What needs a person's attention across the library: the checks behind the
  dashboard's Needs you panel, and the count each one finds. Kept apart from
  the page so it can be tested, and so the page only has to show it.
  """

  alias Cantella.{Authorization, Library, Severity}
  alias Cantella.Accounts.Scope

  @doc """
  Runs every check behind the Needs you panel and returns what each found,
  by name. The checks are independent and mostly waiting on the database, so
  they run side by side. What a user may not see comes back empty.
  """
  @spec gather(Scope.t()) :: %{atom() => term()}
  def gather(%Scope{} = scope) do
    can_edit = Authorization.can?(scope, :edit_library)

    [
      wrong_roots: fn -> ok!(Library.misplaced_files(scope)) end,
      tagging: fn -> Cantella.Tagging.attention() end,
      locked: fn -> Cantella.Tagging.Locks.attention() end,
      renames: fn -> Cantella.Renaming.attention() end,
      discogs: fn -> Cantella.Discogs.attention(scope) end,
      musicbrainz: fn -> Cantella.MusicBrainz.attention(scope) end,
      acoustid: fn -> Cantella.AcoustID.attention(scope) end,
      lastfm: fn -> Cantella.LastFm.attention(scope) end,
      tidal: fn -> Cantella.Tidal.attention(scope) end,
      apple_music: fn -> Cantella.AppleMusic.attention(scope) end,
      suggestions: fn -> Cantella.Suggestions.attention(scope) end,
      artwork: fn -> Cantella.Artwork.attention(scope) end,
      copies: fn -> Cantella.Conversion.Upkeep.out_of_date_count() end,
      rips: fn -> Cantella.RipLogs.attention() end,
      replaygain: fn -> Cantella.ReplayGain.attention() end,
      grouping: fn -> if can_edit, do: Cantella.Catalogue.Grouping.disagreements(), else: [] end,
      duplicate_artists: fn ->
        if can_edit, do: Cantella.Catalogue.ArtistMerge.attention(), else: []
      end,
      waiting_downloads: fn -> Cantella.Acquisition.waiting() end,
      backup: fn ->
        if Authorization.can?(scope, :manage_settings), do: Cantella.Backup.attention()
      end,
      missing_tracks: fn -> length(Cantella.Catalogue.MissingTracks.release_ids()) end,
      matches: fn ->
        scope |> Cantella.MatchReview.list() |> Enum.frequencies_by(& &1.level)
      end,
      box_suggestions: fn -> length(Cantella.BoxSets.suggestions()) end,
      upgrades: fn -> Cantella.Acquisition.Upgrades.notices() end,
      recycle_waiting: fn -> Cantella.Library.RecycleBin.waiting() end
    ]
    |> Task.async_stream(fn {name, check} -> {name, check.()} end,
      max_concurrency: 4,
      timeout: :timer.minutes(2)
    )
    |> Map.new(fn {:ok, found} -> found end)
  end

  @doc """
  Every Needs you row's count, by the id of its row, so they can be graded
  (see `Severity.of_id/1`): `[{id, count}]`. `found` is what
  `gather/1` returned together with the page's `:overview`, `:tagging`,
  `:discogs`, `:musicbrainz`, `:suggestions`, `:acoustid`, `:lastfm`,
  `:tidal`, `:apple_music`, `:artwork`, `:rips` and `:scan_problems`.
  """
  @spec counts(map()) :: [{String.t(), non_neg_integer()}]
  def counts(found) do
    assigns = found
    o = assigns.overview
    t = assigns.tagging
    d = assigns.discogs
    mb = assigns.musicbrainz
    flag = fn on? -> if(on?, do: 1, else: 0) end
    matches = Map.get(assigns, :matches) || %{}

    [
      {"missing", o.missing},
      {"unreadable", o.unreadable},
      {"no-snapshot", o.no_snapshot},
      {"audio-changed", o.audio_changed},
      {"damaged-audio", o.damaged_audio},
      {"possible-moves", o.possible_moves},
      {"duplicates", o.duplicates},
      {"misplaced", o.misplaced},
      {"not-in-album", o.not_in_album},
      {"unwritten", t.unwritten.count},
      {"ready-to-write", t.ready.count},
      {"tag-conflicts", t.conflicts.count},
      {"locked-changed", assigns.locked.count},
      {"interrupted-renames", assigns.renames.count},
      {"scan-problems", assigns.scan_problems},
      {"discogs-candidates", d.candidates.count},
      {"discogs-editions", d.editions.count},
      {"discogs-conflicts", d.conflicts.count},
      {"grouping", length(assigns.grouping)},
      {"suggested-values",
       length(assigns.suggestions.values) + length(assigns.suggestions.grouping)},
      {"discogs-failing", flag.(d.failing)},
      {"musicbrainz-editions", mb.editions.count},
      {"musicbrainz-conflicts", mb.conflicts.count},
      {"musicbrainz-failing", flag.(mb.failing)},
      {"acoustid-doubtful",
       assigns.acoustid.doubtful.count + Map.get(assigns.acoustid, :unplaced, %{count: 0}).count},
      {"acoustid-failing", flag.(assigns.acoustid.failing)},
      {"lastfm-refused", flag.(assigns.lastfm.refused)},
      {"tidal-refused", flag.(assigns.tidal.refused)},
      {"apple-music-refused", flag.(assigns.apple_music.refused)},
      {"artwork", assigns.artwork.count},
      {"copies", assigns.copies},
      {"rips", assigns.rips.count},
      {"rip-mismatches", assigns.rips.mismatches},
      {"rip-disagreements", assigns.rips.disagreements},
      {"rips-unread", assigns.rips.unread},
      {"replaygain-missing", length(assigns.replaygain.missing)},
      {"replaygain-outdated", length(assigns.replaygain.outdated)},
      {"downloads", length(assigns.waiting_downloads)},
      {"backup", flag.(assigns.backup)},
      {"upgraded-", length(assigns.upgrades)},
      {"recycle-bin", length(assigns.recycle_waiting)},
      {"missing-tracks", assigns.missing_tracks},
      {"matches-wrong", Map.get(matches, :error, 0)},
      {"matches-differs", Map.get(matches, :warning, 0)},
      {"box-sets", assigns.box_suggestions},
      {"duplicate-artists", length(assigns.duplicate_artists)}
    ]
  end

  @doc "How many things in all there are to look at."
  @spec total(map()) :: non_neg_integer()
  def total(found), do: found |> counts() |> Enum.sum_by(&elem(&1, 1))

  @doc "How many of the things to look at are of each level: `%{wrong: n, differs: n, note: n}`."
  @spec levels(map()) :: %{Severity.level() => non_neg_integer()}
  def levels(found) do
    by_level = Enum.group_by(counts(found), &Severity.of_id(elem(&1, 0)))

    Map.new(Severity.levels(), fn level ->
      {level, by_level |> Map.get(level, []) |> Enum.sum_by(&elem(&1, 1))}
    end)
  end

  defp ok!({:ok, found}), do: found
end
