defmodule Cantella.Catalogue.Discographies do
  @moduledoc """
  Discography as listed Release Groups: on refresh, Discogs and/or
  MusicBrainz fetch results are merged and written as Release Groups with
  External Links. Sources don't each own a Discography row of albums;
  identity matching happens at write time (ADR-0012).
  """

  import Ecto.Query

  alias Cantella.{Discogs, ExternalLink, Repo}
  alias Cantella.Catalogue.ReleaseGroup
  alias Cantella.Discogs.Item

  @doc """
  Rebuild listed Release Groups for an artist from Discogs and/or
  MusicBrainz fetch results.

  Options:

    * `:discogs` - `[Item.t()]` from a Discogs fetch; when omitted, the
      Discogs side is reconstructed from currently listed Release Groups
      that have Discogs External Links
    * `:musicbrainz` - `[%{mbid, title, year, kind, discogs_master_id, ...}]`;
      when omitted, reconstructed from listed Release Groups with
      MusicBrainz External Links
  """
  def rebuild(artist_id, opts \\ []) do
    discogs =
      case Keyword.fetch(opts, :discogs) do
        {:ok, items} -> Enum.filter(items, &(is_nil(&1.official) or &1.official))
        :error -> reconstruct_discogs(artist_id)
      end

    musicbrainz =
      case Keyword.fetch(opts, :musicbrainz) do
        {:ok, groups} -> groups
        :error -> reconstruct_musicbrainz(artist_id)
      end

    merged = merge(discogs, musicbrainz)
    now = DateTime.utc_now()
    kept_ids = MapSet.new()

    kept_ids =
      Enum.reduce(merged, kept_ids, fn entry, kept ->
        rg = upsert_release_group!(artist_id, entry, now)
        MapSet.put(kept, rg.id)
      end)

    previously =
      Repo.all(
        from g in ReleaseGroup,
          where: g.artist_id == ^artist_id and g.listed == true,
          select: g.id
      )

    gone = Enum.reject(previously, &MapSet.member?(kept_ids, &1))

    if gone != [] do
      Repo.update_all(from(g in ReleaseGroup, where: g.id in ^gone), set: [listed: false])
    end

    :ok
  end

  ## Reconstruct from listed Release Groups

  defp reconstruct_discogs(artist_id) do
    for {rg, link} <- listed_links(artist_id, "discogs") do
      resource = link.details["resource"] || "release"

      %Item{
        item_type: resource,
        discogs_id: link.external_id,
        title: rg.title,
        year: rg.year,
        thumb: rg.thumb,
        main_release_id: link.details["main_release_id"],
        kind: rg.kind,
        official: rg.official,
        inserted_at: rg.first_seen_at || rg.inserted_at
      }
    end
  end

  defp reconstruct_musicbrainz(artist_id) do
    discogs_by_rg =
      listed_links(artist_id, "discogs")
      |> Enum.group_by(fn {rg, _} -> rg.id end, fn {_, link} -> link end)

    for {rg, link} <- listed_links(artist_id, "musicbrainz") do
      master =
        Enum.find_value(discogs_by_rg[rg.id] || [], fn l ->
          if l.details["resource"] == "master", do: l.external_id
        end)

      %{
        mbid: link.external_id,
        title: link.name || rg.title,
        year: rg.year,
        kind: rg.kind,
        discogs_master_id: master,
        inserted_at: rg.first_seen_at || rg.inserted_at
      }
    end
  end

  defp listed_links(artist_id, source) do
    Repo.all(
      from g in ReleaseGroup,
        join: l in ExternalLink,
        on: l.subject_id == g.id and l.subject_type == "release_group",
        where: g.artist_id == ^artist_id and g.listed == true,
        where: l.source == ^source and l.status == :linked,
        select: {g, l}
    )
  end

  ## Merge (same algorithm as the former Checklist.merge/2)

  # One entry per album: Discogs items, each with the MusicBrainz release
  # groups linked to it, then release groups on MusicBrainz alone. A
  # release group MusicBrainz links to no Master joins the one Master — or,
  # when Discogs never made a Master, the one release — of the same title
  # and year, when each side has exactly one.
  defp merge(items, groups) do
    masters = for i <- items, i.item_type == "master", into: MapSet.new(), do: i.discogs_id
    linked = for g <- groups, g.discogs_master_id, into: MapSet.new(), do: g.discogs_master_id
    same = &{Discogs.name_key(&1.title), &1.year}

    unlinked_masters =
      items
      |> Enum.filter(&(&1.item_type == "master" and not MapSet.member?(linked, &1.discogs_id)))
      |> Enum.group_by(same)

    unlinked_releases =
      items
      |> Enum.filter(&(&1.item_type == "release"))
      |> Enum.group_by(same)

    {groups, joined_releases} =
      groups
      |> Enum.group_by(&(&1.discogs_master_id || same.(&1)))
      |> Enum.flat_map_reduce(MapSet.new(), fn
        {{_title, _year} = key, [group]}, acc ->
          case unlinked_masters[key] do
            [master] ->
              {[%{group | discogs_master_id: master.discogs_id}], acc}

            _ ->
              case unlinked_releases[key] do
                [release] ->
                  {[%{group | discogs_master_id: release.discogs_id}],
                   MapSet.put(acc, release.discogs_id)}

                _ ->
                  {[group], acc}
              end
          end

        {_key, groups}, acc ->
          {groups, acc}
      end)

    joined = Enum.group_by(groups, & &1.discogs_master_id)

    from_discogs =
      for item <- items do
        linked =
          if item.item_type == "master" or MapSet.member?(joined_releases, item.discogs_id),
            do: Map.get(joined, item.discogs_id, []),
            else: []

        %{
          item: %{item | kind: item.kind || Enum.find_value(linked, & &1.kind)},
          keys: [key(item) | Enum.map(linked, &{"release-group", &1.mbid})],
          titles: [item.title | Enum.map(linked, & &1.title)],
          sources: if(linked == [], do: ["discogs"], else: ["discogs", "musicbrainz"]),
          thumb: item.thumb,
          official: item.official,
          year: item.year
        }
      end

    alone =
      for group <- groups,
          not MapSet.member?(masters, group.discogs_master_id),
          not MapSet.member?(joined_releases, group.discogs_master_id) do
        %{
          item: %Item{
            item_type: "release-group",
            discogs_id: group.mbid,
            title: group.title,
            year: group.year,
            kind: group.kind,
            official: true,
            inserted_at: Map.get(group, :inserted_at)
          },
          keys: [{"release-group", group.mbid}],
          titles: [group.title],
          sources: ["musicbrainz"],
          thumb: nil,
          official: true,
          year: group.year
        }
      end

    (from_discogs ++ alone)
    |> Enum.with_index()
    |> Enum.sort_by(fn {e, i} -> {is_nil(e.item.year), e.item.year, e.item.title, i} end)
    |> Enum.map(&elem(&1, 0))
  end

  defp key(%Item{item_type: type, discogs_id: id}), do: {type, id}

  ## Persist

  defp upsert_release_group!(artist_id, entry, now) do
    existing = find_release_group(artist_id, entry.keys)

    first_seen_at =
      case existing do
        %ReleaseGroup{listed: true, first_seen_at: %DateTime{} = at} -> at
        _ -> now
      end

    attrs = %{
      title: entry.item.title,
      artist_id: artist_id,
      year: entry.year,
      kind: entry.item.kind,
      thumb: entry.thumb || (existing && existing.thumb),
      official: entry.official,
      listed: true,
      first_seen_at: first_seen_at
    }

    rg =
      case existing do
        nil ->
          Repo.insert!(
            struct(
              %ReleaseGroup{},
              Map.merge(attrs, %{
                id: Ecto.UUID.generate(),
                inserted_at: DateTime.truncate(now, :second),
                updated_at: DateTime.truncate(now, :second)
              })
            )
          )

        rg ->
          rg
          |> Ecto.Changeset.change(Map.put(attrs, :updated_at, DateTime.truncate(now, :second)))
          |> Repo.update!()
      end

    upsert_links!(rg, entry)
    rg
  end

  defp find_release_group(artist_id, keys) do
    keys
    |> Enum.map(fn {resource, id} ->
      source = source_for(resource)

      Repo.one(
        from g in ReleaseGroup,
          join: l in ExternalLink,
          on: l.subject_id == g.id and l.subject_type == "release_group",
          where: g.artist_id == ^artist_id,
          where: l.source == ^source and l.external_id == ^id,
          limit: 1
      )
    end)
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq_by(& &1.id)
    |> List.first()
  end

  defp upsert_links!(rg, entry) do
    titles = entry.titles
    item = entry.item

    wanted =
      for {resource, id} <- entry.keys do
        source = source_for(resource)
        title = title_for(resource, id, item, titles)

        details =
          case resource do
            "master" ->
              %{"resource" => "master", "main_release_id" => item.main_release_id}
              |> Map.reject(fn {_, v} -> is_nil(v) end)

            "release" ->
              %{"resource" => "release"}

            "release-group" ->
              %{"resource" => "release-group"}
          end

        # Drop the same source+id from any other Release Group first.
        Repo.delete_all(
          from l in ExternalLink,
            where: l.subject_type == "release_group",
            where: l.source == ^source and l.external_id == ^id,
            where: l.subject_id != ^rg.id
        )

        Repo.insert!(
          %ExternalLink{
            subject_type: "release_group",
            subject_id: rg.id,
            source: source,
            external_id: id,
            name: title,
            status: :linked,
            origin: :crossed,
            details: details
          },
          on_conflict: {:replace, [:name, :status, :origin, :details, :updated_at]},
          conflict_target: [:subject_type, :subject_id, :source, :external_id]
        )

        {source, id}
      end
      |> MapSet.new()

    # Drop links on this RG that the merge no longer wants.
    Repo.all(
      from l in ExternalLink,
        where: l.subject_type == "release_group" and l.subject_id == ^rg.id,
        where: l.status == :linked
    )
    |> Enum.reject(&MapSet.member?(wanted, {&1.source, &1.external_id}))
    |> Enum.each(&Repo.delete!/1)
  end

  defp source_for("release-group"), do: "musicbrainz"
  defp source_for(_discogs), do: "discogs"

  defp title_for("release-group", id, item, titles) do
    if item.item_type == "release-group" and item.discogs_id == id do
      item.title
    else
      Enum.find(titles, &(&1 != item.title)) || item.title
    end
  end

  defp title_for(_resource, _id, item, _titles), do: item.title
end
