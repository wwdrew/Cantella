defmodule Cantella.Discogs.Completionist do
  @moduledoc """
  Completionist mode (#70): a User tracking every edition of an album,
  not just the album. Set On or Off for the whole library, an Artist, or
  a Discogs Master; the most specific setting wins, and each User's are
  their own. Off unless set.

  An album tracked this way opens into its official editions on the
  Discography checklist, from Discogs's versions and MusicBrainz's
  releases together (#66, decision 7). An edition is owned only through a
  Release linked to exactly it on either side. Editions are fetched only
  for albums some User tracks, and again weekly.
  """

  import Ecto.Query

  alias Cantella.{Authorization, Discogs, ExternalLink, Repo}
  alias Cantella.Accounts.Scope
  alias Cantella.Catalogue.ReleaseGroup
  alias Cantella.Discogs.{CompletionistSetting, Version, VersionList}

  @stale_after_days 7

  ## Settings

  @doc """
  A User's settings: `%{library: boolean, artists: %{id => boolean},
  masters: %{discogs_id => boolean}}`.
  """
  def settings(%Scope{user: user}), do: settings_of(user.id)

  defp settings_of(user_id) do
    rows = Repo.all(from s in CompletionistSetting, where: s.user_id == ^user_id)
    at = fn level -> for r <- rows, r.level == level, into: %{}, do: {r.subject, r.on} end

    %{
      library: Map.get(at.("library"), "", false),
      artists: at.("artist"),
      masters: at.("master")
    }
  end

  @doc "Whether a Master by an Artist is tracked edition by edition under these settings."
  def on?(settings, artist_id, master_id) do
    case {settings.masters[master_id], settings.artists[artist_id]} do
      {on, _} when is_boolean(on) -> on
      {nil, on} when is_boolean(on) -> on
      _ -> settings.library
    end
  end

  @doc "A level's own setting: `:on`, `:off` or `:inherit`."
  def setting(settings, :artist, id), do: own(settings.artists[id])
  def setting(settings, :master, id), do: own(settings.masters[id])

  defp own(true), do: :on
  defp own(false), do: :off
  defp own(nil), do: :inherit

  @doc """
  Sets the User's own Completionist mode: for the `:library` (`true` or
  `false`), or an `:artist` or `:master` (`:on`, `:off` or `:inherit`).
  """
  def set(%Scope{} = scope, :library, _subject, on) when is_boolean(on),
    do: put(scope, "library", "", on)

  def set(%Scope{} = scope, level, subject, value)
      when level in [:artist, :master] and value in [:on, :off, :inherit] do
    if value == :inherit do
      with :ok <- Authorization.authorize(scope, :view_library) do
        Repo.delete_all(
          from s in CompletionistSetting,
            where:
              s.user_id == ^scope.user.id and s.level == ^to_string(level) and
                s.subject == ^subject
        )

        Discogs.broadcast()
      end
    else
      put(scope, to_string(level), subject, value == :on)
    end
  end

  defp put(scope, level, subject, on) do
    with :ok <- Authorization.authorize(scope, :view_library) do
      Repo.insert!(
        %CompletionistSetting{user_id: scope.user.id, level: level, subject: subject, on: on},
        on_conflict: {:replace, [:on, :updated_at]},
        conflict_target: [:user_id, :level, :subject]
      )

      queue_needed()
      Discogs.broadcast()
    end
  end

  ## Versions

  @doc """
  Queues fetching the versions of every Master some User tracks and
  whose versions were never fetched, or over a week ago.
  """
  def queue_needed do
    stale = DateTime.add(DateTime.utc_now(), -@stale_after_days, :day)

    fresh =
      Repo.all(
        from l in VersionList,
          where: not is_nil(l.refreshed_at) and l.refreshed_at >= ^stale,
          select: l.master_id
      )
      |> MapSet.new()

    if Discogs.configured?(),
      do: needed() |> Enum.reject(&MapSet.member?(fresh, &1)) |> Enum.each(&queue/1)

    if Cantella.MusicBrainz.configured?(),
      do:
        Cantella.MusicBrainz.Versions.queue_needed(
          Cantella.Discogs.Checklist.tracked_release_groups()
        )

    :ok
  end

  # Every Master some User has On, directly or by inheriting.
  defp needed do
    users =
      Repo.all(from s in CompletionistSetting, where: s.on, distinct: true, select: s.user_id)

    masters =
      Repo.all(
        from g in ReleaseGroup,
          join: l in ExternalLink,
          on: l.subject_id == g.id and l.subject_type == "release_group",
          where: g.listed == true,
          where: l.source == "discogs" and l.status == :linked,
          where: fragment("?->>'resource'", l.details) == "master",
          select: {g.artist_id, l.external_id}
      )

    for user_id <- users,
        settings = settings_of(user_id),
        {artist_id, master_id} <- masters,
        on?(settings, artist_id, master_id),
        uniq: true,
        do: master_id
  end

  defp queue(master_id) do
    Discogs.queue(
      %{"task" => "versions", "master_id" => master_id},
      "Discogs · versions of Master #{master_id}",
      2,
      unique: true
    )
  end

  @doc false
  def fetch(master_id) do
    with {:ok, versions} <- fetch_all(master_id) do
      {:ok, _} =
        Repo.transact(fn ->
          list =
            case Repo.get_by(VersionList, master_id: master_id) do
              nil -> Repo.insert!(%VersionList{master_id: master_id})
              list -> list
            end

          Repo.delete_all(from v in Version, where: v.list_id == ^list.id)

          versions
          |> Enum.uniq_by(& &1["id"])
          |> Enum.with_index()
          |> Enum.each(fn {v, position} -> Repo.insert!(version(list, v, position)) end)

          {:ok,
           list
           |> Ecto.Changeset.change(refreshed_at: DateTime.utc_now(:second))
           |> Repo.update!()}
        end)

      Discogs.broadcast()
    end
  end

  # Official versions only: a bootleg's descriptions say "Unofficial Release".
  defp fetch_all(master_id, page \\ 1, acc \\ []) do
    case Discogs.get("/masters/#{master_id}/versions", per_page: 100, page: page) do
      {:ok, %{"versions" => versions} = body} ->
        acc =
          acc ++
            Enum.reject(versions, &String.contains?(&1["format"] || "", "Unofficial Release"))

        if page < (get_in(body, ["pagination", "pages"]) || 1),
          do: fetch_all(master_id, page + 1, acc),
          else: {:ok, acc}

      {:ok, _} ->
        {:ok, acc}

      {:error, :not_found} ->
        {:ok, acc}

      error ->
        error
    end
  end

  defp version(list, v, position) do
    %Version{
      list_id: list.id,
      discogs_id: "#{v["id"]}",
      title: v["title"],
      year:
        case Integer.parse(to_string(v["released"] || "")) do
          {year, _} when year > 0 -> year
          _ -> nil
        end,
      country: v["country"],
      formats:
        List.wrap(v["major_formats"]) ++
          ((v["format"] || "") |> String.split(", ") |> Enum.reject(&(&1 == ""))),
      label: v["label"],
      catno: v["catno"],
      thumb: Discogs.image(v["thumb"]),
      position: position
    }
  end

  @doc "The fetched versions of these Masters: `master_id => [Version]` (missing until fetched)."
  def versions(master_ids) do
    Repo.all(
      from l in VersionList,
        where: l.master_id in ^master_ids and not is_nil(l.refreshed_at),
        preload: :versions
    )
    |> Map.new(&{&1.master_id, &1.versions})
  end
end
