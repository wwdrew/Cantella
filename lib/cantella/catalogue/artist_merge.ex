defmodule Cantella.Catalogue.ArtistMerge do
  @moduledoc """
  Folds one Artist into another: everything of `drop` becomes `keep`'s, and
  `drop` goes. For when one Artist was made twice (the same name, one with a
  MusicBrainz ID and one without).

  Releases, Tracks, Recordings, Release Groups, tag changes and Downloads
  move across. What Discogs and MusicBrainz said about `drop` is kept only
  where `keep` has nothing of its own, and the rest is dropped to be fetched
  again. Files are never touched.
  """
  import Ecto.Query, only: [from: 2]

  alias Cantella.{Authorization, Repo}
  alias Cantella.Accounts.Scope
  alias Cantella.Catalogue.{Artist, ArtistNotDuplicate, Release}

  # Rows that simply change owner.
  @moved ~w(releases tracks recordings release_groups tag_changes downloads)

  # At most one row per Artist: move `drop`'s only when `keep` has none.
  @one_each ~w(discogs_discographies musicbrainz_discographies discogs_searches
               artist_acquisition)

  @doc "Merges `drop` into `keep` (Artist IDs). Returns the kept Artist."
  def merge!(keep_id, drop_id) when keep_id != drop_id do
    Repo.transact(fn ->
      keep = Repo.get!(Artist, keep_id)
      drop = Repo.get!(Artist, drop_id)

      for table <- @moved, do: move!(table, keep_id, drop_id)
      for table <- @one_each, do: move_unless_held!(table, keep_id, drop_id)
      move_wanted!(keep_id, drop_id)
      move_split!(keep_id, drop_id)

      # Whatever is left of `drop` (related artists, split members) goes with it.
      Repo.delete!(drop)

      keep =
        keep
        |> Ecto.Changeset.change(%{
          musicbrainz_id: keep.musicbrainz_id || drop.musicbrainz_id,
          sort_name: keep.sort_name || drop.sort_name
        })
        |> Repo.update!()

      {:ok, keep}
    end)
    |> then(fn {:ok, keep} -> keep end)
  end

  defp move!(table, keep_id, drop_id) do
    Repo.query!("UPDATE #{table} SET artist_id = $1 WHERE artist_id = $2", [
      Ecto.UUID.dump!(keep_id),
      Ecto.UUID.dump!(drop_id)
    ])
  end

  defp move_unless_held!(table, keep_id, drop_id) do
    Repo.query!(
      "UPDATE #{table} SET artist_id = $1 WHERE artist_id = $2 " <>
        "AND NOT EXISTS (SELECT 1 FROM #{table} WHERE artist_id = $1)",
      [Ecto.UUID.dump!(keep_id), Ecto.UUID.dump!(drop_id)]
    )
  end

  # What was decided about `drop`'s name moves to `keep` unless `keep` has its
  # own. The split's key is the Artist itself (and its members point at that
  # key), so it's copied rather than re-pointed; `drop`'s own copy goes with
  # it. Splits that listed `drop` as a member list `keep` instead.
  defp move_split!(keep_id, drop_id) do
    args = [Ecto.UUID.dump!(keep_id), Ecto.UUID.dump!(drop_id)]

    Repo.query!(
      """
      INSERT INTO artist_splits (artist_id, status, source, parts, user_id, inserted_at, updated_at)
      SELECT $1, status, source, parts, user_id, inserted_at, updated_at
      FROM artist_splits
      WHERE artist_id = $2 AND NOT EXISTS (SELECT 1 FROM artist_splits WHERE artist_id = $1)
      """,
      args
    )

    Repo.query!(
      """
      INSERT INTO artist_split_members (split_id, member_id, position)
      SELECT $1, member_id, position FROM artist_split_members
      WHERE split_id = $2 AND $1 NOT IN (SELECT split_id FROM artist_split_members)
      """,
      args
    )

    Repo.query!(
      """
      UPDATE artist_split_members m SET member_id = $1
      WHERE m.member_id = $2 AND NOT EXISTS (
        SELECT 1 FROM artist_split_members k WHERE k.split_id = m.split_id AND k.member_id = $1)
      """,
      args
    )
  end

  # Wanted items are one per item and Edition: move the ones `keep` lacks.
  defp move_wanted!(keep_id, drop_id) do
    Repo.query!(
      """
      UPDATE wanted w SET artist_id = $1
      WHERE w.artist_id = $2 AND NOT EXISTS (
        SELECT 1 FROM wanted k
        WHERE k.artist_id = $1 AND k.item_type = w.item_type AND k.item_id = w.item_id
          AND k.edition_id IS NOT DISTINCT FROM w.edition_id)
      """,
      [Ecto.UUID.dump!(keep_id), Ecto.UUID.dump!(drop_id)]
    )
  end

  @doc """
  The key Artists are compared by to find one made twice: their name key
  without a leading "the", so "Dandy Warhols" and "The Dandy Warhols" meet.
  """
  def same_key(name_key), do: String.replace(name_key || "", ~r/^the\s+/, "")

  @doc """
  Artists that look like one Artist made more than once, as groups of
  `[keep, drop, ...]`: the same name, where at most one of them has a
  MusicBrainz ID (two different IDs are two real Artists). The one with an
  ID is first, else the oldest. Names an Editor said are different are left
  out.
  """
  def duplicates do
    said_different = Repo.all(from n in ArtistNotDuplicate, select: n.name_key) |> MapSet.new()

    from(a in Artist, order_by: [asc: a.inserted_at])
    |> Repo.all()
    |> Enum.group_by(&same_key(&1.name_key))
    |> Map.values()
    |> Enum.filter(fn group ->
      match?([_, _ | _], group) and
        not MapSet.member?(said_different, same_key(hd(group).name_key)) and
        length(Enum.uniq(for %{musicbrainz_id: id} when not is_nil(id) <- group, do: id)) <= 1
    end)
    |> Enum.map(fn group ->
      Enum.sort_by(group, &{is_nil(&1.musicbrainz_id), &1.inserted_at})
    end)
    |> Enum.sort_by(&String.downcase(hd(&1).name))
  end

  @doc """
  Each duplicate group with what an Editor needs to choose between them:
  `%{key, name, artists: [%{artist, releases, titles}]}`.
  """
  def review do
    for [first | _] = group <- duplicates() do
      %{
        key: same_key(first.name_key),
        name: first.name,
        artists:
          for artist <- group do
            titles =
              Repo.all(
                from r in Release,
                  where: r.artist_id == ^artist.id,
                  order_by: r.title,
                  select: r.title
              )

            %{artist: artist, releases: length(titles), titles: titles}
          end
      }
    end
  end

  @doc """
  The other Artist an Editor means by a typed name, ignoring case,
  punctuation and a leading "the": `{:ok, artist}` or `:error`.
  """
  def find_other(name, %Artist{id: id}) do
    key = same_key(Cantella.Catalogue.key(name || ""))

    Repo.all(from a in Artist, where: a.id != ^id)
    |> Enum.find(&(same_key(&1.name_key) == key))
    |> case do
      nil -> :error
      artist -> {:ok, artist}
    end
  end

  @doc "What merging `drop` into `keep` moves: `%{releases: n, tracks: n}`."
  def preview(%Artist{id: drop_id}) do
    %{
      releases: Repo.aggregate(from(r in Release, where: r.artist_id == ^drop_id), :count),
      tracks:
        Repo.aggregate(
          from(t in Cantella.Catalogue.Track, where: t.artist_id == ^drop_id),
          :count
        )
    }
  end

  @doc """
  An Editor's merge of `drop` into `keep`. Two Artists that MusicBrainz
  knows by different IDs are two real people, so they aren't joined.
  """
  def merge(%Scope{} = scope, keep_id, drop_id) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         %Artist{} = keep <- Repo.get(Artist, keep_id),
         %Artist{} = drop <- Repo.get(Artist, drop_id) do
      if keep.musicbrainz_id && drop.musicbrainz_id && keep.musicbrainz_id != drop.musicbrainz_id,
        do: {:error, :different_people},
        else: {:ok, merge!(keep_id, drop_id)}
    else
      nil -> {:error, :gone}
      error -> error
    end
  end

  @doc "Says these Artists are different people, so they stop being flagged."
  def not_duplicates(%Scope{} = scope, name_key) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      Repo.insert!(%ArtistNotDuplicate{name_key: name_key}, on_conflict: :nothing)
      :ok
    end
  end

  @doc "Merges every other Artist in the group into `keep_id`."
  def merge_group(%Scope{} = scope, name_key, keep_id) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      merge_group!(name_key, keep_id)
    end
  end

  defp merge_group!(name_key, keep_id) do
    case Enum.find(duplicates(), &(same_key(hd(&1).name_key) == name_key)) do
      nil ->
        {:error, :gone}

      group ->
        drops = for a <- group, a.id != keep_id, do: a.id

        if length(drops) == length(group) do
          {:error, :gone}
        else
          for id <- drops, do: merge!(keep_id, id)
          :ok
        end
    end
  end

  @doc "How many names are flagged, for Needs attention."
  def attention, do: duplicates()
end
