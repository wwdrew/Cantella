defmodule Cantella.Catalogue.Grouping do
  @moduledoc """
  Release Groups: which Releases are editions of one album.

  Only the files and Editors decide (ADR-0011). Releases are grouped when
  their tags share a MusicBrainz release group ID or a Discogs Master ID,
  when they're editions split from one Release by their Edition details
  (including catalogue numbers that were stuck in the album title, and
  reissues whose years differ), or when an Editor said "Same album as…";
  never by title alone. An Editor's "Not the same album" keeps two
  Releases apart whatever their tags say.

  One held edition opens that Release; several open the album overview
  that lists each edition.

  Where tags and Editors disagree, the Editor's choice stands and the pair
  waits in Needs attention until an Editor keeps their choice or follows
  the tags. Tags disagreeing among themselves (one Discogs Master, two
  MusicBrainz release groups) don't group either, and wait the same way.

  Regrouping runs after every cataloguing and every choice, and keeps a
  Release Group's id while most of its Releases stay in it.
  """

  import Ecto.Query

  alias Cantella.{Authorization, Repo}
  alias Cantella.Accounts.Scope
  alias Cantella.Catalogue.{Names, Release, ReleaseGroup, ReleaseGroupChoice}

  @topic "release_groups"

  ## Regrouping

  @doc "Works out every Release's Release Group again."
  def regroup! do
    releases =
      Repo.all(
        from r in Release,
          order_by: [asc_nulls_last: r.year, asc: r.inserted_at],
          select:
            map(r, [
              :id,
              :title,
              :artist_id,
              :year,
              :catalog_number,
              :barcode,
              :media,
              :release_group_id,
              :release_group_mbid,
              :discogs_master_id,
              :grouping_key
            ])
      )

    choices = Repo.all(ReleaseGroupChoice)
    apart = for c <- choices, !c.same, into: MapSet.new(), do: {c.release_id, c.other_release_id}

    edges =
      (tag_edges(releases) ++
         for(c <- choices, c.same, do: {c.release_id, c.other_release_id}))
      |> Enum.reject(&MapSet.member?(apart, pair(&1)))

    components = components(Enum.map(releases, & &1.id), edges)
    by_id = Map.new(releases, &{&1.id, &1})

    {:ok, _} =
      Repo.transact(fn ->
        Repo.query!("SELECT pg_advisory_xact_lock(hashtext('release_groups'))")
        assign_groups!(components, by_id)
        {:ok, :done}
      end)

    broadcast()
  end

  # Pairs of Releases whose tags put them together: the same MusicBrainz
  # release group, or the same Discogs Master unless their MusicBrainz
  # release groups differ.
  defp tag_edges(releases) do
    by_mbid =
      for {mbid, members} <- Enum.group_by(releases, & &1.release_group_mbid),
          mbid != nil,
          edge <- pairs(members),
          do: edge

    by_master =
      for {master, members} <- Enum.group_by(releases, & &1.discogs_master_id),
          master != nil,
          {a, b} = edge <- pairs(members),
          not differ?(a.release_group_mbid, b.release_group_mbid),
          do: edge

    # Same album artist, title and year, told apart only by Edition details.
    split =
      for {base, members} <- Enum.group_by(releases, &split_from/1),
          base != nil,
          edge <- pairs(members),
          do: edge

    # Catalogue numbers left in the album tag (before peeling on place)
    # still mean the same album as a clean title of the same year.
    peeled =
      for {key, members} <- Enum.group_by(releases, &peeled_album_year/1),
          key != nil,
          {a, b} = edge <- pairs(members),
          not differ?(a.release_group_mbid, b.release_group_mbid),
          not differ?(a.discogs_master_id, b.discogs_master_id),
          do: edge

    # Reissues keep their own year but are still editions of one album when
    # their Edition details differ (never title+artist alone — "Animal"
    # 2018 and 2019 stay apart).
    reissues =
      for {key, members} <- Enum.group_by(releases, &peeled_album/1),
          key != nil,
          {a, b} = edge <- pairs(members),
          a.year != b.year,
          not differ?(a.release_group_mbid, b.release_group_mbid),
          not differ?(a.discogs_master_id, b.discogs_master_id),
          distinct_editions?(a, b),
          do: edge

    # A boxed copy is the same album as one of its title held on its own,
    # whatever the box's edition says (ADR-0016).
    boxed =
      for {key, members} <- Enum.group_by(releases, &peeled_album/1),
          key != nil,
          {a, b} = edge <- pairs(members),
          boxed?(a) or boxed?(b),
          not differ?(a.release_group_mbid, b.release_group_mbid),
          do: edge

    edges = by_mbid ++ by_master ++ split ++ peeled ++ reissues ++ boxed
    Enum.map(edges, fn {a, b} -> {a.id, b.id} end)
  end

  defp boxed?(%{grouping_key: "box:" <> _}), do: true
  defp boxed?(_release), do: false

  defp split_from(%{grouping_key: "tags:" <> _ = key}), do: key |> String.split("|ed:") |> hd()
  defp split_from(_release), do: nil

  defp peeled_album(%{artist_id: nil}), do: nil
  defp peeled_album(%{title: nil}), do: nil

  defp peeled_album(%{artist_id: artist_id, title: title}),
    do: {artist_id, Names.key(Names.peel_album(title))}

  defp peeled_album_year(%{year: nil}), do: nil

  defp peeled_album_year(release) do
    case peeled_album(release) do
      nil -> nil
      {artist_id, title} -> {artist_id, title, release.year}
    end
  end

  # Two Releases look like editions of one album when they carry different
  # catalogue numbers, barcodes or media (from fields or peeled titles).
  defp distinct_editions?(a, b) do
    ea = edition_of(a)
    eb = edition_of(b)

    Enum.any?([:catalog_number, :barcode, :media], fn field ->
      ea[field] != nil and eb[field] != nil and ea[field] != eb[field]
    end)
  end

  defp edition_of(release) do
    catno = release.catalog_number || peel_catno(release.title)

    %{
      catalog_number: comparable(catno),
      barcode: comparable(release.barcode),
      media: comparable(release.media)
    }
  end

  defp peel_catno(nil), do: nil
  defp peel_catno(title), do: elem(Names.peel_catalog(title), 1)

  defp comparable(nil), do: nil

  defp comparable(value) do
    case value |> String.downcase() |> String.replace(~r/[\s._\/-]/u, "") do
      "" -> nil
      value -> value
    end
  end

  defp pairs(members),
    do: for({a, i} <- Enum.with_index(members), b <- Enum.drop(members, i + 1), do: {a, b})

  defp differ?(a, b), do: a != nil and b != nil and a != b

  defp pair({a, b}), do: if(a < b, do: {a, b}, else: {b, a})

  # Connected groups of ids, each in the order given (earliest first).
  defp components(ids, edges) do
    parents =
      Enum.reduce(edges, Map.new(ids, &{&1, &1}), fn {a, b}, parents -> union(parents, a, b) end)

    {roots, _parents} = Enum.map_reduce(ids, parents, fn id, p -> find(p, id) end)

    ids
    |> Enum.zip(roots)
    |> Enum.group_by(&elem(&1, 1), &elem(&1, 0))
    |> Map.values()
  end

  defp union(parents, a, b) do
    {ra, parents} = find(parents, a)
    {rb, parents} = find(parents, b)
    if ra == rb, do: parents, else: Map.put(parents, rb, ra)
  end

  defp find(parents, id) do
    case parents[id] do
      ^id ->
        {id, parents}

      parent ->
        {root, parents} = find(parents, parent)
        {root, Map.put(parents, id, root)}
    end
  end

  # Each group keeps the id most of its Releases already had, unless a
  # bigger group took it first; its title, artist and year are its earliest
  # Release's.
  defp assign_groups!(components, by_id) do
    now = DateTime.utc_now(:second)

    {kept, _taken} =
      components
      |> Enum.sort_by(&(-length(&1)))
      |> Enum.map_reduce(MapSet.new(), fn ids, taken ->
        existing =
          ids
          |> Enum.map(&by_id[&1].release_group_id)
          |> Enum.reject(&(is_nil(&1) or MapSet.member?(taken, &1)))
          |> Enum.frequencies()
          |> Enum.max_by(&elem(&1, 1), fn -> nil end)

        id = (existing && elem(existing, 0)) || Ecto.UUID.generate()
        {{id, ids}, MapSet.put(taken, id)}
      end)

    rows =
      for {id, ids} <- kept do
        first = by_id[hd(ids)]

        %{
          id: id,
          title: first.title,
          artist_id: first.artist_id,
          year: first.year,
          inserted_at: now,
          updated_at: now
        }
      end

    for chunk <- Enum.chunk_every(rows, 500) do
      Repo.insert_all(ReleaseGroup, chunk,
        on_conflict: {:replace, [:title, :artist_id, :year, :updated_at]},
        conflict_target: :id
      )
    end

    for {id, ids} <- kept,
        moved = Enum.filter(ids, &(by_id[&1].release_group_id != id)),
        moved != [] do
      Repo.update_all(from(r in Release, where: r.id in ^moved), set: [release_group_id: id])
    end

    # Keep listed Discography entries even with no held Releases.
    Repo.delete_all(
      from g in ReleaseGroup,
        as: :g,
        where: g.listed == false,
        where: not exists(from r in Release, where: r.release_group_id == parent_as(:g).id)
    )
  end

  ## Reading

  @doc "The other Releases in a Release's Release Group, earliest first."
  def editions(%Release{release_group_id: nil}), do: []

  def editions(%Release{} = release) do
    Repo.all(
      from r in Release,
        where: r.release_group_id == ^release.release_group_id and r.id != ^release.id,
        order_by: [asc_nulls_last: r.year, asc: r.title],
        preload: :artist
    )
  end

  @doc """
  Where tags and choices disagree, for Needs attention or one Release's
  page: `%{releases: {a, b}, reason, choice}`, `choice` being the
  Editor's (nil when it's the tags disagreeing among themselves). Kept
  choices aren't listed.
  """
  def disagreements(release_id \\ nil) do
    releases =
      Repo.all(
        from r in Release,
          where: not is_nil(r.release_group_mbid) or not is_nil(r.discogs_master_id)
      )

    choices = Repo.all(from c in ReleaseGroupChoice, preload: [:release, :other_release])
    chosen = Map.new(choices, &{{&1.release_id, &1.other_release_id}, &1})

    from_tags =
      for {master, members} <- Enum.group_by(releases, & &1.discogs_master_id),
          master != nil,
          {a, b} <- pairs(members),
          differ?(a.release_group_mbid, b.release_group_mbid),
          not Map.has_key?(chosen, pair({a.id, b.id})),
          do: %{releases: ordered(a, b), reason: :tags_disagree, choice: nil}

    from_choices =
      for c <- choices,
          is_nil(c.kept_at),
          reason = against_tags(c),
          reason != nil,
          do: %{releases: {c.release, c.other_release}, reason: reason, choice: c}

    (from_tags ++ from_choices)
    |> Enum.filter(fn %{releases: {a, b}} -> release_id in [nil, a.id, b.id] end)
  end

  defp ordered(a, b), do: if(a.id < b.id, do: {a, b}, else: {b, a})

  defp against_tags(%ReleaseGroupChoice{same: true, release: a, other_release: b}) do
    if differ?(a.release_group_mbid, b.release_group_mbid), do: :tags_say_apart
  end

  defp against_tags(%ReleaseGroupChoice{same: false, release: a, other_release: b}) do
    if same?(a.release_group_mbid, b.release_group_mbid) or
         same?(a.discogs_master_id, b.discogs_master_id),
       do: :tags_say_same
  end

  defp same?(a, b), do: a != nil and a == b

  ## Choosing

  @doc "Same album as…: puts `release_id` in `other_id`'s Release Group."
  def same_album(%Scope{} = scope, release_id, other_id) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         {:ok, release, other} <- two_releases(release_id, other_id) do
      choose!(scope, release.id, other.id, true)
      regroup!()
    end
  end

  @doc """
  Not the same album: takes a Release out of its Release Group, and keeps
  it apart from every Release in it from now on.
  """
  def not_same_album(%Scope{} = scope, release_id) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         %Release{} = release <- Repo.get(Release, release_id) do
      for other <- editions(release), do: choose!(scope, release.id, other.id, false)
      regroup!()
    else
      nil -> {:error, :not_found}
      error -> error
    end
  end

  @doc """
  Settles a disagreement: `:keep` keeps the Editor's choice, `:follow`
  drops it so the tags decide, and `:same` / `:apart` choose for two
  Releases whose tags disagree.
  """
  def settle(%Scope{} = scope, release_id, other_id, how)
      when how in [:keep, :follow, :same, :apart] do
    with :ok <- Authorization.authorize(scope, :edit_library),
         {:ok, release, other} <- two_releases(release_id, other_id) do
      {a, b} = pair({release.id, other.id})
      choice = Repo.get_by(ReleaseGroupChoice, release_id: a, other_release_id: b)

      case {how, choice} do
        {:keep, %ReleaseGroupChoice{}} ->
          choice |> Ecto.Changeset.change(kept_at: DateTime.utc_now(:second)) |> Repo.update!()

        {:follow, %ReleaseGroupChoice{}} ->
          Repo.delete!(choice)

        {how, _} when how in [:same, :apart] ->
          choose!(scope, a, b, how == :same, DateTime.utc_now(:second))

        _ ->
          :ok
      end

      regroup!()
    end
  end

  defp two_releases(id, other_id) do
    with false <- id == other_id,
         %Release{} = release <- Repo.get(Release, id),
         %Release{} = other <- Repo.get(Release, other_id) do
      {:ok, release, other}
    else
      _ -> {:error, :not_found}
    end
  end

  defp choose!(scope, id, other_id, same, kept_at \\ nil) do
    {a, b} = pair({id, other_id})

    Repo.insert!(
      %ReleaseGroupChoice{
        release_id: a,
        other_release_id: b,
        same: same,
        user_id: scope.user.id,
        kept_at: kept_at
      },
      on_conflict: {:replace, [:same, :user_id, :kept_at, :updated_at]},
      conflict_target: [:release_id, :other_release_id]
    )
  end

  ## Updates

  @doc "Subscribes to `{:release_groups, :changed}`."
  def subscribe, do: Cantella.Events.subscribe(@topic)

  defp broadcast, do: Cantella.Events.broadcast(@topic, {:release_groups, :changed})
end
