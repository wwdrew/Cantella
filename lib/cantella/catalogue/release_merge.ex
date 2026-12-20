defmodule Cantella.Catalogue.ReleaseMerge do
  @moduledoc """
  One album that was catalogued as two Releases because its files carry
  two different MusicBrainz release IDs. Merging gives the smaller
  Release's files the larger one's ID, as one Tag Change an Editor
  previews first and can undo, so they group as one Release again and
  stay that way when the library is scanned.
  """
  import Ecto.Query

  alias Cantella.{Authorization, Repo}
  alias Cantella.Accounts.Scope
  alias Cantella.Catalogue.{Release, Track}
  alias Cantella.Library.AudioFile
  alias Cantella.Tagging.BulkFields

  @doc """
  Other Releases of the same Artist that are likely the same album split
  in two, each `%{release, tracks}`: those with the same title, and those
  whose files sit in the same folder (a second disc tagged with its own
  album name).
  """
  def candidates(%Release{artist_id: nil}), do: []

  def candidates(%Release{} = release) do
    key = normal(release.title)
    folders = folders(release.id)

    for other <-
          Repo.all(
            from r in Release,
              where: r.artist_id == ^release.artist_id and r.id != ^release.id
          ),
        normal(other.title) == key or shares_folder?(other.id, folders) do
      %{release: other, tracks: track_count(other.id)}
    end
  end

  defp shares_folder?(id, folders), do: not MapSet.disjoint?(folders(id), folders)

  # The folders a Release's files are in, as {storage root, folder}.
  defp folders(release_id) do
    Repo.all(
      from f in AudioFile,
        join: t in Track,
        on: t.id == f.track_id,
        where: t.release_id == ^release_id and is_nil(f.missing_since),
        select: {f.storage_root_id, f.relative_path}
    )
    |> MapSet.new(fn {root, path} -> {root, Path.dirname(path)} end)
  end

  @doc """
  What merging `a` and `b` would do: `{:ok, %{keep, drop, plan}}`, `keep`
  the Release that gives its ID (the one with an ID, then the one with
  more Tracks) and `plan` the tag change to preview. Errors: `:no_id`
  when neither has a MusicBrainz release ID, `:unchanged` when the files
  already agree.
  """
  def plan(%Scope{} = scope, a_id, b_id) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         %Release{} = a <- Repo.get(Release, a_id),
         %Release{} = b <- Repo.get(Release, b_id),
         {:ok, keep, drop} <- order(a, b),
         {:ok, plan} <-
           BulkFields.plan(scope, {:release, drop.id}, :release_mbid, keep.musicbrainz_id) do
      {:ok, %{keep: keep, drop: drop, plan: plan, files: length(plan.files)}}
    else
      nil -> {:error, :not_found}
      other -> other
    end
  end

  @doc """
  Merging several Releases into one: `{:ok, %{keep, merges}}`, each merge a
  `plan/3` result into the same `keep`. They must all be one Artist's.
  Errors as `plan/3`, and `:different_artists` or `:too_few`.
  """
  def plan_many(%Scope{} = scope, ids) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         releases = Repo.all(from r in Release, where: r.id in ^ids),
         true <- length(releases) >= 2 || {:error, :too_few},
         true <-
           releases |> Enum.map(& &1.artist_id) |> Enum.uniq() |> length() == 1 ||
             {:error, :different_artists},
         keep = Enum.max_by(releases, &{not is_nil(&1.musicbrainz_id), track_count(&1.id)}),
         true <- not is_nil(keep.musicbrainz_id) || {:error, :no_id} do
      merges =
        for drop <- releases, drop.id != keep.id, reduce: [] do
          merges ->
            case plan(scope, keep.id, drop.id) do
              {:ok, merge} -> merges ++ [merge]
              _ -> merges
            end
        end

      if merges == [], do: {:error, :unchanged}, else: {:ok, %{keep: keep, merges: merges}}
    end
  end

  @doc "Records each merge of `plan_many/2`, one Tag Change apiece."
  def merge_many(%Scope{} = scope, %{merges: merges}) do
    results = Enum.map(merges, &merge(scope, &1))
    if Enum.all?(results, &match?({:ok, _}, &1)), do: :ok, else: {:error, :partial}
  end

  @doc "Records the merge (a `plan/3` result) as one Tag Change, written now."
  def merge(%Scope{} = scope, %{drop: drop, plan: plan}),
    do: BulkFields.create(scope, {:release, drop.id}, plan)

  defp order(%{musicbrainz_id: nil, id: a}, %{musicbrainz_id: nil, id: b}) when a != b,
    do: {:error, :no_id}

  defp order(%{musicbrainz_id: nil} = a, b), do: {:ok, b, a}
  defp order(a, %{musicbrainz_id: nil} = b), do: {:ok, a, b}

  defp order(a, b) do
    if track_count(a.id) >= track_count(b.id), do: {:ok, a, b}, else: {:ok, b, a}
  end

  defp track_count(id), do: Repo.aggregate(from(t in Track, where: t.release_id == ^id), :count)

  defp normal(title), do: title |> to_string() |> String.downcase() |> String.trim()
end
