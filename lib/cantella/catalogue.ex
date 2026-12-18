defmodule Cantella.Catalogue do
  @moduledoc """
  Artists, Releases, Recordings and Tracks, built from embedded tags.

  How files are grouped:

    * **Release:** by MusicBrainz release ID, or else by album artist, album
      title and year. A compilation with no album artist belongs to
      "Various Artists". Discs are part of one Release.
    * **Track:** by disc and track number within its Release (or title when
      there's no number). Two Audio Files on one Track are a Duplicate.
    * **Recording:** one per Track, unless Tracks carry the same MusicBrainz
      recording ID (ADR-0003). Never merged on tag text.

  Rebuilding is idempotent: a file whose tags changed moves to its new
  place, and anything left with no files is removed.

  Browse, search and release/artist pages live in `Cantella.Catalogue.Browse`
  (also available via delegates on this module).
  """

  import Ecto.Query

  alias Cantella.{Activity, Repo}

  alias Cantella.Catalogue.{
    Artist,
    Artwork,
    CatalogueWorker,
    Grouping,
    Names,
    Placer,
    Recording,
    Release,
    Run,
    Track
  }

  alias Cantella.Library.{AudioFile, StorageRoot}

  @typep scope :: Cantella.Accounts.Scope.t()
  @typep unauthorized :: {:error, :unauthorized}
  @typep not_found :: {:error, :not_found | :unauthorized}

  @doc "Queues cataloguing the root's Audio Files that need it."
  @spec start_cataloguing(StorageRoot.t()) :: :ok
  def start_cataloguing(%StorageRoot{} = root) do
    {:ok, _job} =
      %{storage_root_id: root.id}
      |> CatalogueWorker.new(meta: %{label: "Updating the catalogue · #{root.name}"})
      |> Oban.insert()

    Activity.broadcast_change()
    :ok
  end

  @doc """
  Catalogues every present, read Audio File in the root that hasn't been
  catalogued since it was last read, then removes catalogue entries left
  without files. Does nothing for a removed root.
  """
  def perform_cataloguing(root_id, on_progress \\ fn _done, _total -> :ok end) do
    ids =
      Repo.all(
        from f in AudioFile,
          join: r in assoc(f, :storage_root),
          where:
            f.storage_root_id == ^root_id and is_nil(r.detached_at) and
              is_nil(f.missing_since) and is_nil(f.catalogued_at) and
              not is_nil(f.inspected_at),
          order_by: f.relative_path,
          select: f.id
      )

    total = length(ids)
    on_progress.(0, total)

    touched =
      Run.with_run(fn run ->
        Cantella.Tagging.Pending.preloaded(fn ->
          # Their Releases first take the files' current Edition details, so
          # a changed catalogue number doesn't look like another edition.
          ids |> Placer.releases_of() |> Placer.gather!(run)

          # The count is only for progress.
          _done =
            ids
            |> Enum.chunk_every(200)
            |> Enum.reduce(0, fn chunk, done ->
              Repo.all(from f in AudioFile, where: f.id in ^chunk)
              |> Enum.each(&Placer.catalogue_file!(&1, run))

              done = done + length(chunk)
              on_progress.(done, total)
              done
            end)

          Placer.split_shared_ids!(Run.releases(run), run)
          Placer.gather!(Run.releases(run), run)
        end)

        Run.releases(run)
      end)

    remove_orphans!()
    Grouping.regroup!()
    Cantella.BoxSets.sync!()
    Artwork.refresh_pending()
    Cantella.Discogs.after_cataloguing()
    Cantella.MusicBrainz.after_cataloguing()
    Cantella.AcoustID.after_cataloguing()
    Cantella.Editions.look_again_changed(touched)
    Cantella.ReplayGain.queue_sweep()
    # Again now the files have their Releases: read straight after a scan,
    # a disc just split has no Release yet and its logs looked gone.
    Cantella.RipLogs.queue_sweep()
    Cantella.Acquisition.after_cataloguing()
    Cantella.Catalogue.Collaborations.queue_due()
    :ok
  end

  @doc """
  Catalogues files that were in no album, after Cantella wrote their album
  tags.
  """
  def catalogue_added!(file_ids) do
    Run.with_run(fn run ->
      Cantella.Tagging.Pending.preloaded(fn ->
        from(f in AudioFile,
          where: f.id in ^file_ids and is_nil(f.missing_since),
          order_by: f.relative_path
        )
        |> Repo.all()
        |> Enum.each(&Placer.catalogue_file!(&1, run))

        Placer.split_shared_ids!(Run.releases(run), run)
        Placer.gather!(Run.releases(run), run)
      end)
    end)

    remove_orphans!()
    Grouping.regroup!()
    Cantella.BoxSets.sync!()
  end

  @doc """
  Queues cataloguing for every Storage Root with present files that were
  read but not catalogued since, e.g. after an upgrade asked for it.
  """
  def resume do
    Repo.all(
      from r in StorageRoot,
        as: :r,
        where:
          is_nil(r.detached_at) and
            exists(
              from f in AudioFile,
                where:
                  f.storage_root_id == parent_as(:r).id and is_nil(f.missing_since) and
                    is_nil(f.catalogued_at) and not is_nil(f.inspected_at)
            )
    )
    |> Enum.each(&start_cataloguing/1)
  end

  @doc """
  Catalogues a Release's present files again after Cantella wrote their
  tags, keeping the Release itself (ADR-0009): when all its files now say
  the same new title, album artist or year, its grouping key follows them,
  so an edit doesn't make a new Release. If another Release already has
  that key, the files join it. When only some files changed, as when
  tracks are moved to another Release, the Release stays put and those
  files leave it.
  """
  def recatalogue_release!(release_id) do
    with %Release{} = release <- Repo.get(Release, release_id) do
      files =
        Repo.all(
          from f in AudioFile,
            join: t in Track,
            on: f.track_id == t.id,
            where: t.release_id == ^release.id and is_nil(f.missing_since),
            order_by: f.relative_path
        )

      Run.with_run(fn run ->
        Run.touch(run, release.id)

        Cantella.Tagging.Pending.preloaded(fn ->
          Placer.gather!(MapSet.new([release.id]), run)
          Placer.rekey!(release, files, run)
          Enum.each(files, &Placer.catalogue_file!(&1, run))
          Placer.split_shared_ids!(Run.releases(run), run)
          Placer.gather!(Run.releases(run), run)
        end)
      end)

      remove_orphans!()
      Grouping.regroup!()
      Cantella.BoxSets.sync!()
      Artwork.refresh_pending()
    end

    :ok
  end

  @doc "The Artists with these name keys, by key."
  def artists_by_key(keys) do
    Repo.all(from a in Cantella.Catalogue.Artist, where: a.name_key in ^Enum.uniq(keys))
    |> Map.new(&{&1.name_key, &1})
  end

  @doc "Whether any Release of this album is held outside a box set."
  def held_on_its_own?(release_group_id) do
    Repo.exists?(
      from r in Release,
        where: r.release_group_id == ^release_group_id and is_nil(r.box_set_id)
    )
  end

  @doc """
  Renames an Artist in place after an Artist edit was written, so it keeps
  its page and links (ADR-0009). If another Artist already has that name,
  nothing changes here: cataloguing moves the files to that Artist.
  """
  def rename_artist!(artist_id, name) do
    name_key = Names.key(name)

    with %Artist{} = artist <- Repo.get(Artist, artist_id),
         false <-
           Repo.exists?(from a in Artist, where: a.name_key == ^name_key and a.id != ^artist_id) do
      artist |> Ecto.Changeset.change(name: name, name_key: name_key) |> Repo.update!()
    end

    :ok
  end

  # A Track whose files were all moved to the Recycle Bin (a disc image
  # once split, say) goes, unless it's all its Release has left: then the
  # Release, its links and edition stay until other files join it. Its
  # files are placed again should they come back.
  defp remove_recycled_tracks! do
    ids =
      Repo.all(
        from t in Track,
          as: :t,
          where:
            exists(from f in AudioFile, where: f.track_id == parent_as(:t).id) and
              not exists(
                from f in AudioFile,
                  where: f.track_id == parent_as(:t).id and is_nil(f.recycled_at)
              ) and
              exists(
                from o in Track,
                  join: f in AudioFile,
                  on: f.track_id == o.id,
                  where:
                    o.release_id == parent_as(:t).release_id and o.id != parent_as(:t).id and
                      is_nil(f.recycled_at)
              ),
          select: t.id
      )

    if ids != [] do
      Repo.update_all(from(f in AudioFile, where: f.track_id in ^ids),
        set: [track_id: nil, catalogued_at: nil]
      )

      Repo.delete_all(from t in Track, where: t.id in ^ids)
    end
  end

  @doc "The Artist with this name (as catalogue names compare), or nil."
  @spec artist_named(String.t() | nil) :: Artist.t() | nil
  def artist_named(nil), do: nil
  def artist_named(name), do: Repo.get_by(Artist, name_key: Names.key(name))

  @doc "An Artist on their own, or nil when they're gone or `id` isn't one."
  @spec find_artist(term()) :: Artist.t() | nil
  def find_artist(id) do
    case Ecto.UUID.cast(id) do
      {:ok, id} -> Repo.get(Artist, id)
      :error -> nil
    end
  end

  @doc "A Release on its own, without tracks or files, or nil when it's gone."
  @spec find_release(Ecto.UUID.t()) :: Release.t() | nil
  def find_release(id), do: Repo.get(Release, id)

  @doc "How many listed Artists or Albums the library has, for the sidebar."
  @spec count(:artists | :albums) :: non_neg_integer()
  def count(:artists), do: Repo.aggregate(listed_artists(), :count)
  def count(:albums), do: Repo.aggregate(Release, :count)

  defdelegate grouping_key_for(fields, album_artist), to: Placer
  defdelegate album_folder(relative_path), to: Placer
  defdelegate catalogue_file!(file), to: Placer
  defdelegate artist_named!(name), to: Placer
  defdelegate key(text), to: Names

  ## Cleaning up

  @doc false
  def remove_orphans! do
    remove_recycled_tracks!()

    Repo.delete_all(
      from t in Track,
        as: :t,
        where: not exists(from f in AudioFile, where: f.track_id == parent_as(:t).id)
    )

    Repo.delete_all(
      from r in Recording,
        as: :r,
        where:
          not exists(from t in Track, where: t.recording_id == parent_as(:r).id) and
            not exists(from f in AudioFile, where: f.recording_id == parent_as(:r).id)
    )

    Repo.delete_all(
      from r in Release,
        as: :r,
        where: not exists(from t in Track, where: t.release_id == parent_as(:r).id)
    )

    Repo.delete_all(
      from a in Artist,
        as: :a,
        # An Artist someone added is kept until they remove it.
        where: is_nil(a.added_at),
        # One of the artists in a split credit (#177) stays with it.
        where:
          not exists(from r in Release, where: r.artist_id == parent_as(:a).id) and
            not exists(from t in Track, where: t.artist_id == parent_as(:a).id) and
            not exists(from r in Recording, where: r.artist_id == parent_as(:a).id) and
            not exists(
              from m in Cantella.Catalogue.ArtistSplitMember,
                where: m.member_id == parent_as(:a).id
            )
    )

    Cantella.Discogs.remove_orphans!()
    Cantella.MusicBrainz.remove_orphans!()
  end

  ## Reading

  # Browse/search/list live in `Cantella.Catalogue.Browse`. Kept here so
  # existing callers and the context façade stay stable.

  @spec stats(scope) ::
          {:ok,
           %{tracks: non_neg_integer(), releases: non_neg_integer(), artists: non_neg_integer()}}
          | unauthorized
  defdelegate stats(scope), to: Cantella.Catalogue.Browse
  defdelegate list_releases(scope), to: Cantella.Catalogue.Browse
  defdelegate list_releases(scope, opts), to: Cantella.Catalogue.Browse
  defdelegate list_release_groups(scope), to: Cantella.Catalogue.Browse
  defdelegate list_release_groups(scope, opts), to: Cantella.Catalogue.Browse
  defdelegate browse_albums(scope), to: Cantella.Catalogue.Browse
  defdelegate browse_albums(scope, opts), to: Cantella.Catalogue.Browse
  defdelegate albums_before(scope, opts, letter), to: Cantella.Catalogue.Browse

  @spec album_totals(scope) ::
          {:ok, %{size: non_neg_integer(), duration_ms: non_neg_integer()}} | unauthorized
  defdelegate album_totals(scope), to: Cantella.Catalogue.Browse
  defdelegate album_families(scope), to: Cantella.Catalogue.Browse
  defdelegate by_release_group(releases), to: Cantella.Catalogue.Browse
  @spec recent_releases(scope, pos_integer()) :: {:ok, [Release.t()]} | unauthorized
  defdelegate recent_releases(scope, limit), to: Cantella.Catalogue.Browse
  defdelegate added_per_week(scope, weeks), to: Cantella.Catalogue.Browse
  @spec get_release(scope, term()) :: {:ok, Release.t()} | not_found
  defdelegate get_release(scope, id), to: Cantella.Catalogue.Browse

  @spec get_album(scope, term()) ::
          {:ok, %{group: Cantella.Catalogue.ReleaseGroup.t(), releases: [Release.t()]}}
          | not_found
  defdelegate get_album(scope, id), to: Cantella.Catalogue.Browse
  defdelegate list_artists(scope), to: Cantella.Catalogue.Browse
  defdelegate list_artists(scope, opts), to: Cantella.Catalogue.Browse
  defdelegate browse_artists(scope), to: Cantella.Catalogue.Browse
  defdelegate browse_artists(scope, opts), to: Cantella.Catalogue.Browse
  defdelegate listed_artists(), to: Cantella.Catalogue.Browse
  defdelegate artists_before(scope, opts, letter), to: Cantella.Catalogue.Browse

  @spec get_artist(scope, term()) ::
          {:ok, %{optional(atom()) => term(), artist: Artist.t()}} | not_found
  defdelegate get_artist(scope, id), to: Cantella.Catalogue.Browse

  @spec search(scope, String.t()) ::
          {:ok, %{artists: list(), releases: list(), tracks: list()}} | unauthorized
  defdelegate search(scope, text), to: Cantella.Catalogue.Browse

  @spec search(scope, String.t(), pos_integer()) ::
          {:ok, %{artists: list(), releases: list(), tracks: list()}} | unauthorized
  defdelegate search(scope, text, limit), to: Cantella.Catalogue.Browse
  defdelegate choose_releases(scope, text), to: Cantella.Catalogue.Browse
  defdelegate choose_releases(scope, text, opts), to: Cantella.Catalogue.Browse
  defdelegate copies(release), to: Cantella.Catalogue.Browse
  defdelegate duplicate?(track), to: Cantella.Catalogue.Browse

  @doc "The Track an Audio File is on, with its Release and artists, or nil."
  @spec track_for(AudioFile.t()) :: Track.t() | nil
  def track_for(%AudioFile{track_id: nil}), do: nil

  def track_for(%AudioFile{track_id: id}) do
    Repo.one(from t in Track, where: t.id == ^id, preload: [:artist, release: :artist])
  end
end
