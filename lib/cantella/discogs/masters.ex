defmodule Cantella.Discogs.Masters do
  @moduledoc """
  Linking a Release to its Discogs Master (the album, as Discogs groups
  every edition of it) when its edition can't be told. The Master's own
  tracklist, title, artist, year and genres are true of the album however it
  was pressed, so they are taken; the label, catalogue number, barcode,
  country and media of one pressing are not, and a Master link never
  offers them. It stands aside once an edition is linked. Only the database
  changes.

  The link is `source: "discogs_master"`. It's made when the Release's tags
  name a Master, or when every edition Discogs lists for it belongs to one
  Master, and the Master's title is the Release's. If the Master lists a
  different number of tracks than the Release has, its tracklist is left
  out, so a suggestion never numbers the wrong track.
  """

  import Ecto.Query

  alias Cantella.{Authorization, Discogs, Editions, ExternalLink, Repo}
  alias Cantella.Accounts.Scope
  alias Cantella.Catalogue.Release

  @source "discogs_master"

  @doc "The source name Master links carry."
  def source, do: @source

  @doc "Asks for a Master to be read and linked, in the background."
  def queue(release_id, master_id, title) do
    Discogs.queue(
      %{"task" => "master_link", "release_id" => release_id, "master_id" => "#{master_id}"},
      "Discogs · read the master of #{title}",
      3
    )
  end

  @doc """
  Called when no edition is sure: queues linking the Master every viable
  candidate belongs to, or the one the tags name.
  """
  def link_agreed(%Release{} = release, candidates) do
    masters =
      candidates
      |> Enum.map(& &1[:master_id])
      |> Enum.reject(&(&1 in [nil, 0, "", "0"]))
      |> Enum.map(&"#{&1}")
      |> Enum.uniq()

    wanted =
      case {masters, release.discogs_master_id} do
        {[one], _} -> one
        {[], tagged} when tagged not in [nil, ""] -> "#{tagged}"
        _ -> nil
      end

    if wanted && is_nil(Discogs.linked("release", release.id)) && is_nil(linked(release.id)),
      do: queue(release.id, wanted, release.title)

    :ok
  end

  @doc false
  def perform(release_id, master_id) do
    with %Release{} = release <- Repo.get(Release, release_id) |> Repo.preload(:artist),
         nil <- Discogs.linked("release", release_id),
         nil <- linked(release_id) do
      case Discogs.get("/masters/#{master_id}") do
        {:ok, master} ->
          make(release, master_id, master)

        {:error, :not_found} ->
          :ok

        error ->
          error
      end
    else
      _ -> :ok
    end
  end

  defp make(release, master_id, master) do
    ours = Editions.ours(release)

    if same_title?(master["title"], release.title) do
      Repo.insert!(%ExternalLink{
        subject_type: "release",
        subject_id: release.id,
        source: @source,
        external_id: master_id,
        name: master["title"],
        status: :linked,
        origin: :matched,
        details: %{"facts" => facts(master, ours.tracks)}
      })

      Discogs.broadcast()
    end

    :ok
  end

  defp same_title?(a, b),
    do: is_binary(a) and Cantella.Catalogue.key(a) == Cantella.Catalogue.key(b)

  @doc """
  What a Master says of the album: title, artist, original year, genres,
  and its tracklist when it has as many tracks as the Release (`tracks`).
  """
  def facts(master, tracks) do
    artist = Discogs.Facts.credit(master["artists"])
    list = Discogs.Facts.tracklist(master["tracklist"], artist)

    %{
      "album" => master["title"],
      "album_artist" => artist,
      "original_date" =>
        if(is_integer(master["year"]) and master["year"] > 0, do: "#{master["year"]}"),
      "genre" => genres(master),
      "master_id" => if(master["id"], do: "#{master["id"]}"),
      "tracks" => if(length(list) == tracks, do: list)
    }
    |> Map.reject(fn {_field, value} -> value in [nil, "", []] end)
  end

  defp genres(master) do
    case Enum.reject(List.wrap(master["styles"]), &(&1 in [nil, ""])) do
      [] -> Enum.reject(List.wrap(master["genres"]), &(&1 in [nil, ""]))
      styles -> styles
    end
  end

  @doc "Removes a Release's Master link."
  def unlink(%Scope{} = scope, release_id) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      Repo.delete_all(
        from l in ExternalLink,
          where:
            l.subject_type == "release" and l.subject_id == ^release_id and l.source == @source
      )

      Discogs.broadcast()
      :ok
    end
  end

  @doc "The Master's page on Discogs."
  def url(%{external_id: id}), do: "https://www.discogs.com/master/#{id}"

  @doc "The Release's Master link, if it has one."
  def linked(release_id) do
    Repo.one(
      from l in ExternalLink,
        where:
          l.subject_type == "release" and l.subject_id == ^release_id and l.source == @source and
            l.status == :linked
    )
  end
end
