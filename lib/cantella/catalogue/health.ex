defmodule Cantella.Catalogue.Health do
  @moduledoc """
  How healthy the library is: a score from the checks Cantella already
  runs. Each Release passes or fails each check that applies to it, and its
  score is the share it passes. The library's score is the average.

    * `"tags"`: every Track has a title, artist and number, and the Release
      has a date, genre and album artist (Completeness)
    * `"links"`: linked to MusicBrainz or Discogs, the edition or the album:
      one source is enough (ADR-0015). Uncatalogued Releases have none to
      link to, so the check skips them
    * `"artwork"`: no cover, or covers that disagree (Artwork), once checked and not kept; a
      cover only in the folder, or only embedded, is fine
    * `"replaygain"`: ReplayGain written and current, unless it's switched off
    * `"rips"`: no file differs from its rip log, for Releases with rip logs
    * `"matches"`: no link that looks wrong (`Cantella.MatchReview`), for
      Releases linked to MusicBrainz; only Editors can see these

  The checks don't weigh alike (`Cantella.Severity`): a file that differs from
  its rip log or a link that looks wrong counts for most, a missing tag or a
  cover problem for less, a missing link or ReplayGain for least.

  Nothing here is stored or written: it's read from what the other checks
  already hold.
  """

  import Ecto.Query

  alias Cantella.{Artwork, Authorization, ExternalLink, ReplayGain, Repo}
  alias Cantella.Accounts.Scope
  alias Cantella.Catalogue.{Completeness, Release}
  alias Cantella.Library.AudioFile
  alias Cantella.ReplayGain.Set
  alias Cantella.RipLogs.Verification

  @checks ~w(tags links artwork replaygain rips matches)

  # How much each check counts in a Release's score.
  @weights %{
    "rips" => 3.0,
    "matches" => 3.0,
    "tags" => 1.5,
    "artwork" => 1.5,
    "links" => 0.5,
    "replaygain" => 0.5
  }

  # The tags every Release should have. Original date is left out: it's
  # not tagged on most, and wanting it isn't a fault.
  @required_tags [:date, :genre, :album_artist, :title, :artist, :track]

  @doc "Every check's name, in the order they're shown."
  def checks, do: @checks

  @doc """
  The report: `%{releases, score, checks: [%{check, applies, failing}]}`.
  `applies` and `failing` are sets of Release ids; `score` is 0–100, or nil
  with no Releases.
  """
  def report(%Scope{} = scope) do
    with :ok <- Authorization.authorize(scope, :view_library),
         {:ok, completeness} <- Completeness.report(scope) do
      releases = Repo.all(from r in Release, select: {r.id, not is_nil(r.uncatalogued_kind)})
      all = MapSet.new(releases, &elem(&1, 0))
      catalogued = MapSet.new(for({id, false} <- releases, do: id))

      checks =
        [
          {"tags", all, tags_failing(completeness)},
          {"links", catalogued, links_failing(completeness)},
          {"artwork", all, artwork_failing()},
          {"replaygain", all, replaygain_failing()},
          {"rips", ripped(), rips_failing()},
          {"matches", matched(scope), wrong_matches(scope)}
        ]
        |> Enum.reject(fn {check, applies, _failing} ->
          (check == "replaygain" and !ReplayGain.enabled?()) or
            (check == "matches" and MapSet.size(applies) == 0)
        end)
        |> Enum.map(fn {check, applies, failing} ->
          %{check: check, applies: applies, failing: MapSet.intersection(failing, applies)}
        end)

      {:ok, %{releases: MapSet.size(all), score: score(all, checks), checks: checks}}
    end
  end

  @doc """
  The Releases failing a check, or any check with `"any"`.
  """
  def release_ids(%Scope{} = scope, check) when check in @checks or check == "any" do
    with {:ok, %{checks: checks}} <- report(scope) do
      failing =
        for %{check: name, failing: ids} <- checks,
            check in [name, "any"],
            id <- ids,
            into: MapSet.new(),
            do: id

      {:ok, MapSet.to_list(failing)}
    end
  end

  @doc "One Release's score, 0–100, from a report's checks."
  def release_score(id, checks) do
    applicable = Enum.filter(checks, &MapSet.member?(&1.applies, id))
    weight = fn check -> Map.get(@weights, check.check, 1.0) end
    total = applicable |> Enum.map(weight) |> Enum.sum()

    failed =
      applicable |> Enum.filter(&MapSet.member?(&1.failing, id)) |> Enum.map(weight) |> Enum.sum()

    percent(total - failed, total)
  end

  defp score(all, checks) do
    if MapSet.size(all) > 0 do
      total = Enum.sum(for id <- all, do: release_score(id, checks))
      round(total / MapSet.size(all))
    end
  end

  defp percent(_part, whole) when whole == 0, do: 100
  defp percent(part, whole), do: round(part * 100 / whole)

  defp tags_failing(%{fields: fields}) do
    for %{field: field, missing: missing} <- fields,
        field in @required_tags,
        id <- missing,
        into: MapSet.new(),
        do: id
  end

  # Missing from every source, and not linked as an album either.
  defp links_failing(%{fields: fields}) do
    albums =
      Repo.all(
        from l in ExternalLink,
          where:
            l.subject_type == "release" and l.status == :linked and
              l.source in ["musicbrainz_album", "discogs_master"],
          select: l.subject_id
      )
      |> MapSet.new()

    case for %{group: :link, missing: missing} <- fields, do: missing do
      [] -> MapSet.new()
      missing -> missing |> Enum.reduce(&MapSet.intersection/2) |> MapSet.difference(albums)
    end
  end

  defp artwork_failing do
    # A cover in the folder only, or embedded only, is how most libraries
    # are: players read either. Only no cover, or covers that disagree, fail.
    for %{release: release, problems: problems} <- Artwork.list(),
        Enum.any?(problems, &(&1 not in ["folder_only", "embedded_only"])),
        into: MapSet.new(),
        do: release.id
  end

  defp replaygain_failing do
    Repo.all(from s in Set, where: s.status in [:missing, :outdated], select: s.release_id)
    |> MapSet.new()
  end

  defp ripped do
    Repo.all(from v in present_verifications(), distinct: true, select: v.release_id)
    |> MapSet.new()
  end

  defp rips_failing do
    Repo.all(
      from v in present_verifications(),
        where: v.verdict == :mismatch,
        distinct: true,
        select: v.release_id
    )
    |> MapSet.new()
  end

  # Releases linked to MusicBrainz, so there is a match to question.
  defp matched(scope) do
    if Authorization.can?(scope, :edit_library) do
      Repo.all(
        from l in ExternalLink,
          where:
            l.subject_type == "release" and l.source == "musicbrainz" and l.status == :linked,
          select: l.subject_id
      )
      |> MapSet.new()
    else
      MapSet.new()
    end
  end

  defp wrong_matches(scope) do
    for %{level: :error, release: release} <- Cantella.MatchReview.list(scope),
        into: MapSet.new(),
        do: release.id
  end

  # Files that have gone missing leave their verdicts behind.
  defp present_verifications do
    from v in Verification,
      join: f in AudioFile,
      on: f.id == v.audio_file_id,
      where: is_nil(f.missing_since)
  end
end
