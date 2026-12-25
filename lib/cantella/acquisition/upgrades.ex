defmodule Cantella.Acquisition.Upgrades do
  @moduledoc """
  Upgrades (#124, decision 7). An album held below its Quality Profile's
  cutoff, judged by the best file held, stays Wanted, under Cutoff
  Unmet, and keeps being searched for something better. For an album
  not downloaded through Cantella, wanting an upgrade is opt-in. An
  upgrade imports alongside what was held, which is never deleted or
  replaced by Cantella: the older files stay, and Needs attention says
  what was upgraded until an Editor keeps both or moves the lossy files
  to the Recycle Bin.
  """

  import Ecto.Query

  alias Cantella.{Authorization, Repo}
  alias Cantella.Accounts.Scope
  alias Cantella.Acquisition
  alias Cantella.Acquisition.{Download, Rules, Wanted, Wanting}
  alias Cantella.Catalogue.Release
  alias Cantella.Library.{AudioFile, FileType}

  @doc """
  The best quality held of a Release, as a `Rules` quality key, from its
  present files, or nil when it has none.
  """
  def held(release_id) do
    release_id
    |> files()
    |> Enum.map(&quality/1)
    |> Enum.min_by(&rank/1, fn -> nil end)
  end

  defp files(release_id) do
    Repo.all(
      from f in AudioFile,
        join: t in assoc(f, :track),
        where: t.release_id == ^release_id and is_nil(f.missing_since)
    )
  end

  @doc "A file's quality key."
  def quality(%AudioFile{} = file) do
    type = FileType.of(file)
    kbps = div(file.bitrate || 0, 1000)

    cond do
      type.lossless and file.format == :flac and (file.bit_depth || 16) > 16 -> "flac_24"
      type.lossless and file.format == :flac -> "flac"
      type.lossless -> "alac"
      file.format == :mp3 and kbps >= 300 -> "mp3_320"
      file.format == :mp3 and kbps >= 220 -> "mp3_v0"
      file.format == :mp3 and kbps >= 180 -> "mp3_192"
      file.format == :mp3 -> "mp3"
      file.format == :m4a -> "aac"
      file.format == :opus -> "opus"
      file.format == :ogg -> "ogg"
      true -> "unknown"
    end
  end

  defp rank(key), do: Enum.find_index(Rules.qualities(), &(&1 == key)) || 99

  @doc "Whether quality `a` is better than `b`."
  def better?(a, b), do: rank(a) < rank(b)

  @doc "Whether a Release is held at or past its Artist's cutoff."
  def cutoff_met?(%Release{} = release) do
    case {held(release.id), Rules.profiles(release.artist_id).quality} do
      {nil, _} -> false
      {_key, nil} -> true
      {key, profile} -> Rules.cutoff_met?(profile, key)
    end
  end

  ## Wanting an upgrade

  @doc """
  Wants an upgrade of a Release already in the library (opt-in, decision
  7): it's searched for something better than it's held at.
  """
  def want(%Scope{} = scope, %Release{} = release),
    do: want_held(scope, release, held(release.id))

  @doc """
  Wants a complete copy of a Release that has tracks missing: searched for
  like an upgrade, but any quality the Download Rules allow will do, since
  what's held isn't the whole album. Like an upgrade it imports alongside
  what is held, which Cantella never deletes or replaces.
  """
  @spec complete(Scope.t(), Release.t()) :: {:ok, Wanted.t()} | {:error, :unauthorized}
  def complete(%Scope{} = scope, %Release{} = release), do: want_held(scope, release, nil)

  defp want_held(scope, release, held_quality) do
    {source, type, id} =
      cond do
        release.release_group_mbid -> {"musicbrainz", "release-group", release.release_group_mbid}
        release.discogs_master_id -> {"discogs", "master", release.discogs_master_id}
        true -> {"library", "release", release.id}
      end

    with {:ok, wanted} <-
           Wanting.want(scope, %{
             artist_id: release.artist_id,
             source: source,
             item_type: type,
             item_id: to_string(id),
             title: release.title,
             year: release.year
           }) do
      wanted =
        wanted
        |> Ecto.Changeset.change(release_id: release.id, held_quality: held_quality)
        |> Repo.update!()

      {:ok, wanted}
    end
  end

  @doc """
  The Releases among these that `complete_many/2` would search for: those
  with an Artist and nothing Wanted for them already.
  """
  @spec completion_plan(Scope.t(), [Ecto.UUID.t()]) ::
          {:ok, [Release.t()]} | {:error, :unauthorized}
  def completion_plan(%Scope{} = scope, release_ids) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      taken =
        Repo.all(
          from w in Wanted,
            where: w.release_id in ^release_ids and is_nil(w.fulfilled_at),
            select: w.release_id
        )

      {:ok,
       Repo.all(
         from r in Release,
           where:
             r.id in ^release_ids and r.id not in ^taken and not is_nil(r.artist_id) and
               is_nil(r.uncatalogued_kind),
           order_by: [r.title]
       )}
    end
  end

  @doc "Wants a complete copy of each: `{:ok, wanted_ids}`, which `undo_complete/2` takes back."
  @spec complete_many(Scope.t(), [Release.t()]) ::
          {:ok, [Ecto.UUID.t()]} | {:error, :unauthorized}
  def complete_many(%Scope{} = scope, releases) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      ids =
        for release <- releases, {:ok, wanted} <- [complete(scope, release)] do
          wanted.id
        end

      {:ok, ids}
    end
  end

  @doc """
  Takes back what `complete_many/2` wanted, except what already has a
  Download: `{:ok, kept}`, how many were left.
  """
  @spec undo_complete(Scope.t(), [Ecto.UUID.t()]) ::
          {:ok, non_neg_integer()} | {:error, :unauthorized}
  def undo_complete(%Scope{} = scope, wanted_ids) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      busy =
        Repo.all(
          from(d in Download,
            where: d.wanted_id in ^wanted_ids,
            select: d.wanted_id,
            distinct: true
          )
        )

      Enum.each(wanted_ids -- busy, &Wanting.unwant(scope, &1))
      {:ok, length(busy)}
    end
  end

  @doc "Whether the Wanted entry is a search for a complete copy, not an upgrade."
  @spec completing?(Wanted.t()) :: boolean()
  def completing?(%Wanted{release_id: id, held_quality: nil}) when not is_nil(id), do: true
  def completing?(_), do: false

  @doc "The Wanted entry for an upgrade of a Release, or nil."
  def wanted(release_id),
    do:
      Repo.one(
        from w in Wanted, where: w.release_id == ^release_id and is_nil(w.fulfilled_at), limit: 1
      )

  @doc "Wanted → Cutoff Unmet: Wanted entries held below their cutoff."
  def cutoff_unmet(%Scope{} = scope) do
    with :ok <- Authorization.authorize(scope, :view_library) do
      {:ok,
       Repo.all(
         from w in Wanted,
           join: a in assoc(w, :artist),
           where: is_nil(w.fulfilled_at) and not is_nil(w.release_id),
           order_by: [a.name, w.title],
           preload: [artist: a, release: []]
       )}
    end
  end

  ## After an import

  @doc """
  After a Wanted Download is imported: fulfilled when its Release is now
  held at the cutoff; otherwise it stays Wanted, held below the cutoff,
  and is searched for again. An upgrade records what it was held at
  before, for its notice in Needs attention.
  """
  def after_import(%Download{wanted_id: nil}), do: :ok

  def after_import(%Download{release_id: nil} = download), do: Wanting.fulfil(download)

  def after_import(%Download{} = download) do
    download = Repo.preload(download, [:wanted, :release], force: true)
    wanted = download.wanted
    key = held(download.release_id)

    if wanted && wanted.release_id && wanted.held_quality && key &&
         better?(key, wanted.held_quality) do
      download
      |> Ecto.Changeset.change(
        upgrade_from: wanted.held_quality,
        upgrade_release_id: wanted.release_id
      )
      |> Repo.update!()
    end

    cond do
      is_nil(wanted) ->
        :ok

      cutoff_met?(download.release) ->
        wanted
        |> Ecto.Changeset.change(
          fulfilled_at: DateTime.utc_now(),
          release_id: download.release_id,
          held_quality: key
        )
        |> Repo.update!()

      true ->
        wanted =
          wanted
          |> Ecto.Changeset.change(release_id: download.release_id, held_quality: key)
          |> Repo.update!()

        Wanting.queue_search(wanted)
    end

    Acquisition.broadcast()
    :ok
  end

  ## The notice

  @doc "Upgrades not yet dealt with, for Needs attention: newest first."
  def notices do
    Repo.all(
      from d in Download,
        where:
          d.status == :imported and not is_nil(d.upgrade_from) and is_nil(d.notice_dismissed_at),
        order_by: [desc: d.imported_at],
        preload: [:release]
    )
  end

  @doc "The lossy files an upgrade left behind: the older Release's, now held better."
  def lossy_left(%Download{upgrade_release_id: nil}), do: []

  def lossy_left(%Download{upgrade_release_id: release_id}) do
    release_id |> files() |> Enum.reject(&FileType.of(&1).lossless) |> Repo.preload(:storage_root)
  end

  @doc "Keep both: the notice is dismissed, nothing changes."
  def keep_both(%Scope{} = scope, %Download{} = download) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      download =
        download
        |> Ecto.Changeset.change(notice_dismissed_at: DateTime.utc_now())
        |> Repo.update!()

      Acquisition.broadcast()
      {:ok, download}
    end
  end

  @doc "Moves an upgrade's leftover lossy files to the Recycle Bin, then dismisses its notice."
  def remove_lossy(%Scope{} = scope, %Download{} = download) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         files when files != [] <- lossy_left(download),
         {:ok, batch} <-
           Cantella.Library.RecycleBin.recycle(scope, files,
             title:
               "#{(download.release && download.release.title) || download.title}'s lossy files",
             release_id: download.upgrade_release_id,
             download_id: download.id
           ) do
      keep_both(scope, download)
      {:ok, batch}
    else
      [] -> {:error, "There are no lossy files left."}
      error -> error
    end
  end
end
