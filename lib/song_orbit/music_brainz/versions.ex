defmodule SongOrbit.MusicBrainz.Versions do
  @moduledoc """
  The official releases of a MusicBrainz release group, for Completionist
  mode (#66, decision 7): fetched only for release groups some User
  tracks, and again weekly. Each keeps the Discogs release MusicBrainz
  links it to, which joins it to a Discogs version.
  """

  import Ecto.Query

  alias SongOrbit.{MusicBrainz, Repo}
  alias SongOrbit.MusicBrainz.{Version, VersionList}

  @stale_after_days 7

  @doc "Queues fetching these release groups' releases, unless fetched this week."
  def queue_needed(release_groups) do
    stale = DateTime.add(DateTime.utc_now(), -@stale_after_days, :day)

    fresh =
      Repo.all(
        from l in VersionList,
          where: not is_nil(l.refreshed_at) and l.refreshed_at >= ^stale,
          select: l.release_group_mbid
      )
      |> MapSet.new()

    for mbid <- Enum.uniq(release_groups), not MapSet.member?(fresh, mbid) do
      MusicBrainz.queue(
        %{"task" => "versions", "release_group" => mbid},
        "MusicBrainz · releases of a release group",
        2
      )
    end

    :ok
  end

  @doc false
  def fetch(mbid) do
    with {:ok, releases} <- fetch_all(mbid) do
      {:ok, _} =
        Repo.transact(fn ->
          list =
            Repo.get_by(VersionList, release_group_mbid: mbid) ||
              Repo.insert!(%VersionList{release_group_mbid: mbid})

          Repo.delete_all(from v in Version, where: v.list_id == ^list.id)

          releases
          |> Enum.uniq_by(& &1["id"])
          |> Enum.with_index()
          |> Enum.each(fn {r, position} -> Repo.insert!(version(list, r, position)) end)

          {:ok,
           list
           |> Ecto.Changeset.change(refreshed_at: DateTime.utc_now(:second))
           |> Repo.update!()}
        end)

      MusicBrainz.broadcast()
      SongOrbit.Discogs.broadcast()
    end
  end

  defp fetch_all(mbid, offset \\ 0, acc \\ []) do
    case MusicBrainz.get("/release",
           "release-group": mbid,
           status: "official",
           inc: "labels+media+url-rels",
           limit: 100,
           offset: offset
         ) do
      {:ok, %{"releases" => releases} = body} ->
        acc = acc ++ releases

        if releases != [] and offset + length(releases) < (body["release-count"] || 0),
          do: fetch_all(mbid, offset + length(releases), acc),
          else: {:ok, acc}

      {:ok, _} ->
        {:ok, acc}

      {:error, :not_found} ->
        {:ok, acc}

      error ->
        error
    end
  end

  defp version(list, r, position) do
    label_info = List.first(r["label-info"] || []) || %{}

    %Version{
      list_id: list.id,
      mbid: r["id"],
      title: r["title"],
      year:
        case Integer.parse(r["date"] || "") do
          {year, _} when year > 0 -> year
          _ -> nil
        end,
      country: r["country"],
      formats: (r["media"] || []) |> Enum.map(& &1["format"]) |> Enum.reject(&is_nil/1),
      label: get_in(label_info, ["label", "name"]),
      catno:
        if(label_info["catalog-number"] not in [nil, "[none]"], do: label_info["catalog-number"]),
      barcode: if(r["barcode"] not in [nil, ""], do: r["barcode"]),
      discogs_release_id:
        Enum.find_value(r["relations"] || [], fn
          %{"type" => "discogs", "url" => %{"resource" => url}} ->
            case Regex.run(~r{discogs\.com/release/(\d+)}, url) do
              [_, id] -> id
              nil -> nil
            end

          _ ->
            nil
        end),
      position: position
    }
  end

  @doc "The fetched releases of these release groups: `mbid => [Version]` (missing until fetched)."
  def versions(release_groups) do
    Repo.all(
      from l in VersionList,
        where: l.release_group_mbid in ^release_groups and not is_nil(l.refreshed_at),
        preload: :versions
    )
    |> Map.new(&{&1.release_group_mbid, &1.versions})
  end
end
