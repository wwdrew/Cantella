defmodule Cantella.Severity.Releases do
  @moduledoc """
  What each Release and Artist needs, graded by `Cantella.Severity`, from the
  checks Cantella already runs: tags and links, covers, ReplayGain, rip logs,
  damaged or missing files, link conflicts, matches worth a second look and
  missing tracks. Nothing here is stored but the acknowledgements: a kind of
  problem an Editor has said is fine on one album, which then stays quiet
  until it changes.

  The answer is kept for a short while (`:severity_ttl_ms`), since a page of
  covers asks for it on every visit.
  """

  import Ecto.Query

  alias Cantella.{Acknowledgement, Authorization, Repo, Severity}
  alias Cantella.Accounts.Scope
  alias Cantella.Catalogue.{Completeness, Health, MissingTracks, Release, Track}
  alias Cantella.Library.{AudioFile, Roots}

  @type reason :: %{kind: atom(), level: atom(), title: String.t()}
  @type state :: %{level: atom(), work: float(), reasons: [reason()]}

  # The tags a Release should have, and how much each matters.
  @tag_fields %{
    title: {:no_title, :differs, "A track has no title"},
    artist: {:no_artist, :differs, "A track has no artist"},
    track: {:no_track, :differs, "A track has no number"},
    album_artist: {:no_album_artist, :differs, "No album artist"},
    date: {:no_date, :note, "No date"},
    genre: {:no_genre, :note, "No genre"}
  }

  @doc """
  Each Release's state, `%{release_id => state}`: only those with something
  to do. Empty unless the user can view the library.
  """
  @spec states(Scope.t()) :: %{Ecto.UUID.t() => state()}
  def states(%Scope{} = scope) do
    if Authorization.can?(scope, :view_library) do
      cached({:states, Authorization.can?(scope, :edit_library)}, fn -> build(scope) end)
    else
      %{}
    end
  end

  @doc """
  The states to draw as borders on covers: all of them, or none when the
  user has turned borders off (`Severity.borders?/1`).
  """
  @spec cover_states(Scope.t()) :: %{Ecto.UUID.t() => state()}
  def cover_states(%Scope{} = scope),
    do: if(Severity.borders?(scope), do: states(scope), else: %{})

  @doc """
  Each Artist's state, `%{artist_id => state}`, for the border on their
  portrait: the worst of their albums, and how much work there is across
  them. None when the user has turned borders off.
  """
  @spec artists(Scope.t()) :: %{Ecto.UUID.t() => state()}
  def artists(%Scope{} = scope) do
    states = cover_states(scope)

    if states == %{} do
      %{}
    else
      Repo.all(from r in Release, where: not is_nil(r.artist_id), select: {r.artist_id, r.id})
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
      |> Enum.reduce(%{}, fn {artist_id, ids}, acc ->
        case for(id <- ids, s = states[id], do: s) do
          [] -> acc
          mine -> Map.put(acc, artist_id, combine(mine, length(ids)))
        end
      end)
    end
  end

  # One artist: the worst level, and the work spread over all their albums,
  # but never less than half of the worst album's, so one red album shows.
  defp combine(states, albums) do
    worst = states |> Enum.map(& &1.work) |> Enum.max()
    mean = Enum.sum(Enum.map(states, & &1.work)) / albums

    %{
      level: states |> Enum.map(& &1.level) |> Severity.worst(),
      work: max(mean, worst / 2),
      reasons:
        states
        |> Enum.flat_map(& &1.reasons)
        |> Enum.uniq_by(& &1.kind)
        |> Enum.sort_by(&Severity.rank(&1.level))
    }
  end

  @doc "The worst of several Releases' states (an album with several editions), or nil."
  @spec merge([state() | nil]) :: state() | nil
  def merge(states) do
    case Enum.reject(states, &is_nil/1) do
      [] -> nil
      [one] -> one
      many -> combine(many, length(many))
    end
  end

  ## Acknowledging

  @doc """
  Says a kind of problem on an album is fine as it is. Only a `:differs` or
  `:note` can be: a `:wrong` is fixed, not waved through.
  """
  @spec acknowledge(Scope.t(), Ecto.UUID.t(), atom()) :: :ok | {:error, term()}
  def acknowledge(%Scope{} = scope, release_id, kind) when is_atom(kind) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         {:ok, level} <- level_of(kind),
         true <- level != :wrong || {:error, :cannot_acknowledge} do
      Repo.insert!(
        %Acknowledgement{
          release_id: release_id,
          kind: Atom.to_string(kind),
          user_id: scope.user.id
        },
        on_conflict: :nothing
      )

      invalidate()
      :ok
    end
  end

  @doc "Takes an acknowledgement back."
  @spec unacknowledge(Scope.t(), Ecto.UUID.t(), atom() | String.t()) :: :ok | {:error, term()}
  def unacknowledge(%Scope{} = scope, release_id, kind) do
    kind = to_string(kind)

    with :ok <- Authorization.authorize(scope, :edit_library) do
      Repo.delete_all(
        from a in Acknowledgement, where: a.release_id == ^release_id and a.kind == ^kind
      )

      invalidate()
      :ok
    end
  end

  @doc "The kinds acknowledged on a Release."
  @spec acknowledged(Ecto.UUID.t()) :: [String.t()]
  def acknowledged(release_id),
    do: Repo.all(from a in Acknowledgement, where: a.release_id == ^release_id, select: a.kind)

  # What a kind's level is, for the kinds that can be acknowledged.
  defp level_of(kind) do
    cond do
      kind in [
        :match_wrong,
        :link_conflict,
        :rip_mismatch,
        :damaged_audio,
        :unreadable,
        :missing_files
      ] ->
        {:ok, :wrong}

      kind in [:missing_tracks, :artwork, :match_differs] ->
        {:ok, :differs}

      kind in [:unlinked, :replaygain] ->
        {:ok, :note}

      tag = Enum.find(Map.values(@tag_fields), &(elem(&1, 0) == kind)) ->
        {:ok, elem(tag, 1)}

      true ->
        {:error, :unknown_kind}
    end
  end

  @doc "Forgets the kept answer, so the next ask is fresh."
  def invalidate, do: :persistent_term.erase(__MODULE__)

  ## Building

  defp build(scope) do
    acknowledged =
      Repo.all(from a in Acknowledgement, select: {a.release_id, a.kind}) |> MapSet.new()

    [
      tag_reasons(scope),
      health_reasons(scope),
      file_reasons(),
      conflict_reasons(scope),
      match_reasons(scope),
      for(
        id <- MissingTracks.release_ids(),
        do: {id, :missing_tracks, :differs, "Tracks are missing"}
      )
    ]
    |> Enum.concat()
    |> Enum.reject(fn {id, kind, level, _title} ->
      level != :wrong and MapSet.member?(acknowledged, {id, Atom.to_string(kind)})
    end)
    |> Enum.group_by(&elem(&1, 0), fn {_id, kind, level, title} ->
      %{kind: kind, level: level, title: title}
    end)
    |> Map.new(fn {id, reasons} ->
      reasons = reasons |> Enum.uniq_by(& &1.kind) |> Enum.sort_by(&Severity.rank(&1.level))

      {id,
       %{
         level: reasons |> Enum.map(& &1.level) |> Severity.worst(),
         work: Enum.sum(for r <- reasons, do: Severity.weight(r.level)),
         reasons: reasons
       }}
    end)
  end

  defp tag_reasons(scope) do
    case Completeness.report(scope) do
      {:ok, %{fields: fields}} ->
        for %{field: field, missing: missing} <- fields,
            {kind, level, title} <- [@tag_fields[field]],
            id <- missing,
            do: {id, kind, level, title}

      _ ->
        []
    end
  end

  defp health_reasons(scope) do
    case Health.report(scope) do
      {:ok, %{checks: checks}} ->
        for %{check: check, failing: failing} <- checks,
            {kind, level, title} <- [health_kind(check)],
            id <- failing,
            do: {id, kind, level, title}

      _ ->
        []
    end
  end

  # Tags are graded field by field above.
  defp health_kind("links"), do: {:unlinked, :note, "Not linked to MusicBrainz or Discogs"}
  defp health_kind("artwork"), do: {:artwork, :differs, "A cover problem"}
  defp health_kind("replaygain"), do: {:replaygain, :note, "No ReplayGain"}
  defp health_kind("rips"), do: {:rip_mismatch, :wrong, "Differs from its rip log"}
  defp health_kind(_other), do: nil

  defp file_reasons do
    attached = from r in Roots.attached_roots(), select: r.id

    files =
      from f in AudioFile,
        join: t in Track,
        on: t.id == f.track_id,
        where: f.storage_root_id in subquery(attached),
        distinct: t.release_id,
        select: t.release_id

    damaged = where(files, [f], is_nil(f.missing_since) and not is_nil(f.integrity_problem))
    unreadable = where(files, [f], is_nil(f.missing_since) and not is_nil(f.inspection_error))
    missing = where(files, [f], not is_nil(f.missing_since) and is_nil(f.recycled_at))

    for {query, kind, title} <- [
          {damaged, :damaged_audio, "A file is damaged"},
          {unreadable, :unreadable, "A file can't be read"},
          {missing, :missing_files, "Files are missing"}
        ],
        id <- Repo.all(query),
        do: {id, kind, :wrong, title}
  end

  defp conflict_reasons(scope) do
    for source <- ["musicbrainz", "discogs"],
        row <- Cantella.LinkConflicts.list(scope, source),
        row.type == "release",
        do:
          {row.id, :link_conflict, :wrong,
           "Your tags and the #{source_name(source)} link disagree"}
  end

  defp source_name("musicbrainz"), do: "MusicBrainz"
  defp source_name("discogs"), do: "Discogs"

  defp match_reasons(scope) do
    for row <- Cantella.MatchReview.list(scope) do
      if row.level == :error,
        do: {row.release.id, :match_wrong, :wrong, "The linked MusicBrainz release looks wrong"},
        else:
          {row.release.id, :match_differs, :differs, "A detail differs from the linked release"}
    end
  end

  ## Keeping the answer

  # Fresh answers are served as they are. A stale one is served too, while a
  # new one is worked out beside it, so a page of covers never waits on the
  # whole library being checked again. Only the first ask has to wait.
  defp cached(key, fun) do
    ttl = Application.get_env(:cantella, :severity_ttl_ms, 60_000)
    now = System.monotonic_time(:millisecond)
    kept = :persistent_term.get(__MODULE__, %{})

    case kept[key] do
      {at, value} when now - at < ttl ->
        value

      {_at, value} when ttl > 0 ->
        refresh_later(key, fun)
        value

      _ ->
        value = fun.()
        remember(key, value)
        value
    end
  end

  defp remember(key, value) do
    kept = :persistent_term.get(__MODULE__, %{})

    :persistent_term.put(
      __MODULE__,
      Map.put(kept, key, {System.monotonic_time(:millisecond), value})
    )
  end

  defp refresh_later(key, fun) do
    marker = {__MODULE__, :refreshing, key}

    if :persistent_term.get(marker, false) == false do
      :persistent_term.put(marker, true)

      Task.start(fn ->
        try do
          remember(key, fun.())
        after
          :persistent_term.erase(marker)
        end
      end)
    end

    :ok
  end
end
