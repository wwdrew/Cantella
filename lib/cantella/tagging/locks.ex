defmodule Cantella.Tagging.Locks do
  @moduledoc """
  Locked fields (#150): a Release field, or a Track's own field, that
  Cantella never suggests or changes. Locking a whole Release locks each of
  its fields. An Editor edits a locked field only after unlocking it.

  Each lock remembers the value as shown when it was locked. When the
  files hold something else (another tool changed it), it's listed as a
  Locked field changed, to put back or keep. Nothing is written by itself.
  Kept in Cantella's database only, never in files.
  """

  import Ecto.Query

  alias Cantella.{Authorization, Repo, Tagging}
  alias Cantella.Accounts.Scope
  alias Cantella.Catalogue
  alias Cantella.Catalogue.Release
  alias Cantella.Tagging.FieldLock

  @track_fields [
    :title,
    :artist,
    :artist_sort,
    :composer,
    :discsubtitle,
    :isrc,
    :track,
    :disc,
    :recording_mbid,
    :release_track_mbid,
    :artist_mbid,
    :acoustid_id
  ]

  @doc "A Track's own fields that can be locked."
  def track_fields, do: @track_fields

  @doc "The Release fields that can be locked."
  def release_fields, do: Tagging.release_fields() ++ Tagging.id_fields()

  ## Reading

  @doc """
  The locks on Releases: `%{release_id => %{release: %{field => lock},
  tracks: %{track_id => %{field => lock}}}}`. `release_ids` may be `:all`.
  """
  def for_releases(release_ids) do
    query = from(l in FieldLock)

    query =
      if release_ids == :all, do: query, else: where(query, [l], l.release_id in ^release_ids)

    query
    |> Repo.all()
    |> Enum.reduce(%{}, fn lock, acc ->
      field = String.to_existing_atom(lock.field)
      empty = %{release: %{}, tracks: %{}}

      Map.update(acc, lock.release_id, put(empty, lock, field), &put(&1, lock, field))
    end)
  end

  defp put(locks, %FieldLock{track_id: nil} = lock, field),
    do: put_in(locks, [:release, field], lock)

  defp put(locks, lock, field),
    do: update_in(locks, [:tracks, Access.key(lock.track_id, %{})], &Map.put(&1, field, lock))

  @doc "One Release's locks, shaped as for `for_releases/1`."
  def for_release(release_id),
    do: Map.get(for_releases([release_id]), release_id, %{release: %{}, tracks: %{}})

  @doc """
  Takes the locked fields out of a Release's edits, `%{release: %{field =>
  value}, tracks: %{track_id => %{field => value}}}`.
  """
  def drop_locked(edits, %{release: release, tracks: tracks}) do
    %{
      release: Map.drop(edits.release, Map.keys(release)),
      tracks:
        edits.tracks
        |> Map.new(fn {id, changes} -> {id, Map.drop(changes, Map.keys(tracks[id] || %{}))} end)
        |> Map.reject(fn {_id, changes} -> changes == %{} end)
    }
  end

  @doc """
  Every lock whose field the files now hold differently: `%{lock, release,
  track, now}`, by Release title. `now` is the value as shown, or nil.
  """
  def changed do
    for_releases(:all)
    |> Enum.flat_map(fn {release_id, locks} -> changed_in(release_id, locks) end)
    |> Enum.sort_by(& &1.release.title)
  end

  defp changed_in(release_id, locks) do
    release = load_release(release_id)
    values = Tagging.release_values(release)

    release_changes =
      for {field, lock} <- locks.release,
          now = shown(field, values[field]),
          now != lock.value,
          do: %{lock: lock, release: release, track: nil, field: field, now: now}

    track_changes =
      for track <- release.tracks,
          {field, lock} <- Map.get(locks.tracks, track.id, %{}),
          now = track_value(track, field),
          now != lock.value,
          do: %{lock: lock, release: release, track: track, field: field, now: now}

    release_changes ++ track_changes
  end

  defp load_release(release_id) do
    Repo.one!(
      from r in Release,
        where: r.id == ^release_id,
        preload: [tracks: [audio_files: ^from(f in Cantella.Library.AudioFile)]]
    )
  end

  @doc """
  A Release field as its files hold it, from `Tagging.release_values/1`, as
  a lock records it. Several values, as the files differ, show as all of them.
  """
  def shown(field, %{variants: variants}) do
    variants
    |> Enum.map(fn {value, _files} -> Tagging.shown(field, value) end)
    |> Enum.uniq()
    |> case do
      [] -> nil
      [one] -> one
      many -> Enum.map_join(many, " / ", &(&1 || "empty"))
    end
  end

  @doc "A Track's own field as its files hold it, as shown."
  def track_value(track, field) do
    track.audio_files
    |> Enum.reject(& &1.missing_since)
    |> Enum.map(&Tagging.shown(field, Tagging.tag_values(&1)[field]))
    |> Enum.uniq()
    |> case do
      [] -> nil
      [one] -> one
      many -> Enum.map_join(many, " / ", &(&1 || "empty"))
    end
  end

  @doc "How many locked fields changed, and a few of their Releases, for Needs attention."
  def attention do
    changed = changed()

    %{
      count: length(changed),
      examples: changed |> Enum.map(& &1.release) |> Enum.uniq_by(& &1.id) |> Enum.take(3)
    }
  end

  ## Locking

  @doc "Locks a Release field at the value its files hold."
  def lock(%Scope{} = scope, release_id, field) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         true <- field in release_fields() || {:error, :not_lockable} do
      release = load_release(release_id)
      insert!(scope, release.id, nil, field, shown(field, Tagging.release_values(release)[field]))
    end
  end

  @doc "Locks every field of a Release."
  def lock_all(%Scope{} = scope, release_id) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      release = load_release(release_id)
      values = Tagging.release_values(release)

      for field <- release_fields(),
          do: insert!(scope, release.id, nil, field, shown(field, values[field]))

      :ok
    end
  end

  @doc "Locks a Track's own field at the value its files hold."
  def lock_track(%Scope{} = scope, track_id, field) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         true <- field in @track_fields || {:error, :not_lockable} do
      track = Repo.preload(Repo.get!(Catalogue.Track, track_id), :audio_files)
      insert!(scope, track.release_id, track.id, field, track_value(track, field))
    end
  end

  defp insert!(scope, release_id, track_id, field, value) do
    Repo.insert!(
      %FieldLock{
        release_id: release_id,
        track_id: track_id,
        field: to_string(field),
        value: value,
        user_id: scope.user.id
      },
      on_conflict: :nothing,
      conflict_target:
        if(track_id,
          do: {:unsafe_fragment, ~s|("track_id", "field") WHERE track_id IS NOT NULL|},
          else: {:unsafe_fragment, ~s|("release_id", "field") WHERE track_id IS NULL|}
        )
    )

    changed!()
  end

  @doc "Unlocks a Release field, or with `:all`, every one of a Release's locks."
  def unlock(%Scope{} = scope, release_id, :all) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      Repo.delete_all(from l in FieldLock, where: l.release_id == ^release_id)
      changed!()
    end
  end

  def unlock(%Scope{} = scope, release_id, field) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      Repo.delete_all(
        from l in FieldLock,
          where:
            l.release_id == ^release_id and is_nil(l.track_id) and l.field == ^to_string(field)
      )

      changed!()
    end
  end

  @doc "Unlocks a Track's own field."
  def unlock_track(%Scope{} = scope, track_id, field) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      Repo.delete_all(
        from l in FieldLock, where: l.track_id == ^track_id and l.field == ^to_string(field)
      )

      changed!()
    end
  end

  @doc "Keeps the value the files now hold: the lock stays, on it."
  def keep_new(%Scope{} = scope, lock_id) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         %{} = change <- Enum.find(changed(), &(&1.lock.id == lock_id)) || {:error, :not_found} do
      change.lock |> Ecto.Changeset.change(value: change.now) |> Repo.update!()
      changed!()
    end
  end

  @doc "A lock, for putting its value back through the Release editor."
  def get(lock_id), do: Repo.get(FieldLock, lock_id)

  defp changed! do
    # The pages that suggest values listen on these.
    Cantella.Discogs.broadcast()
    Cantella.MusicBrainz.broadcast()
    :ok
  end
end
