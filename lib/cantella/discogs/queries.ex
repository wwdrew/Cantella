defmodule Cantella.Discogs.Queries do
  @moduledoc false
  # Read-side Discogs link/search queries. Editing and jobs stay on `Cantella.Discogs`.

  import Ecto.Query

  alias Cantella.{Authorization, ExternalLink, Repo}
  alias Cantella.Accounts.Scope
  alias Cantella.Catalogue.{Artist, ArtistSplit, ArtistSplitMember, Release, Track}
  alias Cantella.Library.AudioFile
  alias Cantella.Discogs.{Candidate, Search}

  @source "discogs"

  @doc false
  def subject(type, id), do: [subject_type: type, subject_id: id, source: @source]

  @doc "The Discogs link in place for an Artist (`\"artist\"`) or Release (`\"release\"`)."
  def linked(type, subject_id),
    do:
      Repo.one(
        from l in ExternalLink,
          where: ^subject(type, subject_id),
          where: l.status == :linked,
          preload: :user
      )

  @doc "A link the tags ask for while another is in place."
  def conflict(type, subject_id),
    do:
      Repo.one(
        from l in ExternalLink,
          where: ^subject(type, subject_id),
          where: l.status == :conflict,
          limit: 1
      )

  @doc "An Artist's search and its Candidates, or nil when there's none."
  def search_for(artist_id) do
    with %Search{} = search <-
           Repo.one(from s in Search, where: s.artist_id == ^artist_id, preload: :candidates),
         do: mark_rejections(search)
  end

  # Why each Candidate was rejected before, if it was: :unlinked or
  # :none_of_these.
  defp mark_rejections(search) do
    rejections =
      Repo.all(
        from l in ExternalLink,
          where: ^subject("artist", search.artist_id),
          where: l.status == :rejected,
          select: {l.external_id, l.origin}
      )
      |> Map.new(fn {id, origin} ->
        {id, if(origin == :candidate, do: :none_of_these, else: :unlinked)}
      end)

    %{
      search
      | candidates: Enum.map(search.candidates, &%{&1 | rejection: rejections[&1.discogs_id]})
    }
  end

  @doc "A Discogs page for a link."
  def url(%ExternalLink{subject_type: "artist", external_id: id}),
    do: "https://www.discogs.com/artist/#{id}"

  def url(%ExternalLink{subject_type: "release", external_id: id}),
    do: "https://www.discogs.com/release/#{id}"

  def url(%Candidate{discogs_id: id}), do: "https://www.discogs.com/artist/#{id}"

  def url(%Cantella.Editions.Candidate{external_id: id}),
    do: "https://www.discogs.com/release/#{id}"

  @doc """
  Every Artist with Candidates waiting, or being searched for, by name:
  `%{artist, search, releases}`, with the search's Candidates and the
  Artist's Release count.
  """
  def waiting(%Scope{} = scope) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      {:ok,
       Repo.all(
         from [s, a] in waiting_query(:with_searching),
           select: %{
             artist: a,
             search: s,
             releases:
               subquery(
                 from r in Release, where: r.artist_id == parent_as(:a).id, select: count()
               )
           }
       )
       |> Enum.map(&%{&1 | search: &1.search |> Repo.preload(:candidates) |> mark_rejections()})
       |> with_appearances()}
    end
  end

  # What you hold of each Artist other than albums filed under them: the
  # tracks they're credited on, alone or in a split credit such as "Billy
  # Bragg, Andy White & Sinéad O’Connor", so you can tell who they are.
  defp with_appearances(rows) do
    ids = Enum.map(rows, & &1.artist.id)
    appearances = appearances(ids)
    Enum.map(rows, &Map.put(&1, :appears_on, Map.get(appearances, &1.artist.id, [])))
  end

  @doc false
  def appearances(artist_ids) do
    splits =
      Repo.all(
        from m in ArtistSplitMember,
          join: s in ArtistSplit,
          on: s.artist_id == m.split_id and s.status == :split,
          where: m.member_id in ^artist_ids,
          select: {m.member_id, m.split_id}
      )

    credited = Enum.uniq(artist_ids ++ Enum.map(splits, &elem(&1, 1)))

    tracks =
      Repo.all(
        from t in Track,
          join: r in Release,
          on: r.id == t.release_id,
          left_join: ra in Artist,
          on: ra.id == r.artist_id,
          left_join: ca in Artist,
          on: ca.id == t.artist_id,
          left_join: f in AudioFile,
          on: f.track_id == t.id and is_nil(f.missing_since) and is_nil(f.recycled_at),
          where: t.artist_id in ^credited,
          distinct: t.id,
          order_by: [asc: t.id, asc: f.relative_path],
          select: %{
            credited: t.artist_id,
            track: t.title,
            release: r.title,
            release_id: r.id,
            release_artist: ra.name,
            credit: ca.name,
            path: f.relative_path
          }
      )

    for id <- artist_ids, into: %{} do
      mine = [id | for({^id, split} <- splits, do: split)]
      {id, tracks |> Enum.filter(&(&1.credited in mine)) |> Enum.sort_by(&{&1.release, &1.track})}
    end
  end

  @doc false
  def waiting_query(include \\ :waiting) do
    waiting =
      dynamic(
        [s],
        not is_nil(s.searched_at) and is_nil(s.dismissed_at) and
          exists(from c in Candidate, where: c.search_id == parent_as(:s).id)
      )

    filter =
      if include == :with_searching,
        do: dynamic([s], ^waiting or is_nil(s.searched_at)),
        else: waiting

    from s in Search,
      as: :s,
      join: a in assoc(s, :artist),
      as: :a,
      where: ^filter,
      # A split credit (#177) isn't one artist to connect: its members are.
      where:
        not exists(
          from p in Cantella.Catalogue.ArtistSplit,
            where: p.artist_id == parent_as(:s).artist_id and p.status == :split
        ),
      where:
        not exists(
          from l in ExternalLink,
            where:
              l.subject_type == "artist" and l.subject_id == parent_as(:s).artist_id and
                l.status == :linked
        ),
      order_by: a.name
  end
end
