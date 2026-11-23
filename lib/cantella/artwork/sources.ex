defmodule Cantella.Artwork.Sources do
  @moduledoc """
  Edition-exact covers (#64, decisions 5, 6 and 13): the front cover of a
  Release's linked MusicBrainz release, from the Cover Art Archive, and of
  its linked Discogs release. Only ever from a hard link (ADR-0008).
  Fetched when a Release is checked, kept in the `Store`, and fetched
  again when the link changes or a month has passed.

  With no edition link, the album's usual cover instead (decision 7): the
  Cover Art Archive's for the release group (`musicbrainz_group`), or the
  Discogs Master's main image (`discogs_master`), when the album is known
  from tags or from another edition of it. Offered, never chosen for you.
  The Cover Art Archive also says what an edition's other images are
  (back, booklet…), for the Image types setting (decision 9).
  """

  import Ecto.Query

  alias Cantella.{Discogs, MusicBrainz, Repo}
  alias Cantella.Artwork.{Client, Image, Source, Store}
  alias Cantella.Catalogue.Release

  @stale_after_days 30

  # The Cover Art Archive first: its fronts are clean digital covers, where
  # a Discogs first image is often a photo of a sleeve (decision 6).
  @order ["musicbrainz", "discogs", "musicbrainz_group", "discogs_master"]
  @album ["musicbrainz_group", "discogs_master"]

  @doc "The Release's edition links Cantella can fetch covers through: `[{source, external_id}]`."
  def links(release_id) do
    [
      MusicBrainz.configured?() && MusicBrainz.linked("release", release_id) &&
        {"musicbrainz", MusicBrainz.linked("release", release_id).external_id},
      Discogs.configured?() && Discogs.linked("release", release_id) &&
        {"discogs", Discogs.linked("release", release_id).external_id}
    ]
    |> Enum.filter(&is_tuple/1)
  end

  @doc """
  What to fetch covers through: the edition links, else the album's IDs
  from the Release's tags or another Release of the same album.
  """
  def targets(release_id) do
    case links(release_id) do
      [] -> album_ids(release_id)
      links -> links
    end
  end

  defp album_ids(release_id) do
    release = Repo.get!(Release, release_id)

    siblings =
      if release.release_group_id,
        do:
          Repo.all(
            from r in Release,
              where: r.release_group_id == ^release.release_group_id and r.id != ^release.id
          ),
        else: []

    group =
      Enum.find_value([release | siblings], fn r ->
        r.release_group_mbid || fact(MusicBrainz, r.id, "release_group_mbid")
      end)

    master =
      Enum.find_value([release | siblings], fn r ->
        r.discogs_master_id || fact(Discogs, r.id, "master_id")
      end)

    [
      MusicBrainz.configured?() && group && {"musicbrainz_group", group},
      Discogs.configured?() && master && {"discogs_master", master}
    ]
    |> Enum.filter(&is_tuple/1)
  end

  defp fact(source, release_id, key) do
    with true <- source.configured?(),
         %{details: %{"facts" => %{^key => value}}} <- source.linked("release", release_id) do
      value
    else
      _ -> nil
    end
  end

  @doc "Whether the Release's covers need fetching: a link without a fresh, matching answer."
  def due?(release_id) do
    links = targets(release_id)
    fetched = Map.new(rows(release_id), &{&1.source, &1})
    stale = DateTime.add(DateTime.utc_now(), -@stale_after_days, :day)

    Enum.any?(links, fn {source, id} ->
      case fetched[source] do
        %Source{external_id: ^id, fetched_at: at} when not is_nil(at) ->
          DateTime.compare(at, stale) == :lt

        _ ->
          true
      end
    end)
  end

  @doc "Fetches the Release's edition covers, dropping those of sources no longer linked."
  def refresh(release_id) do
    links = targets(release_id)

    # Searched covers (Artwork.Search) aren't the links', so they stay.
    keep = Enum.map(links, &elem(&1, 0)) ++ Cantella.Artwork.Search.sources()

    Repo.delete_all(
      from s in Source,
        where: s.release_id == ^release_id and s.source not in ^keep
    )

    Enum.reduce_while(links, :ok, fn {source, id}, :ok ->
      case fetch(source, id) do
        {:ok, images, extras} ->
          now = DateTime.utc_now(:second)

          Repo.insert!(
            %Source{
              release_id: release_id,
              source: source,
              external_id: id,
              images: images,
              extras: extras,
              fetched_at: now
            },
            on_conflict: [
              set: [
                external_id: id,
                images: images,
                extras: extras,
                fetched_at: now,
                updated_at: now
              ]
            ],
            conflict_target: [:release_id, :source]
          )

          {:cont, :ok}

        {:error, _} = error ->
          {:halt, error}
      end
    end)
  end

  defp fetch(source, mbid) when source in ["musicbrainz", "musicbrainz_group"] do
    kind = if source == "musicbrainz", do: :release, else: :release_group

    case Client.cover_art(mbid, kind) do
      {:ok, %{"images" => images}} ->
        front = Enum.find(images, &(&1["front"] == true))

        # Only an edition's other images are offered; an album's are another edition's.
        extras =
          if kind == :release,
            do:
              for(
                image <- images,
                image != front,
                is_binary(image["image"]),
                do: %{"types" => image["types"] || [], "url" => image["image"]}
              ),
            else: []

        with {:ok, found} <- download(front, & &1["image"]), do: {:ok, found, extras}

      {:ok, _} ->
        {:ok, [], []}

      {:error, :not_found} ->
        {:ok, [], []}

      error ->
        error
    end
  end

  defp fetch(source, id) when source in ["discogs", "discogs_master"] do
    path = if source == "discogs", do: "/releases/#{id}", else: "/masters/#{id}"

    case Discogs.get(path) do
      {:ok, found} ->
        images = found["images"] || []

        with {:ok, front} <-
               (Enum.find(images, &(&1["type"] == "primary")) || List.first(images))
               |> download(& &1["uri"]),
             do: {:ok, front, []}

      {:error, :not_found} ->
        {:ok, [], []}

      error ->
        error
    end
  end

  defp download(nil, _url), do: {:ok, []}

  defp download(image, url) do
    case url.(image) && Client.download(url.(image)) do
      {:ok, bytes} ->
        sha = Store.put(bytes)
        Cantella.Catalogue.Artwork.store(bytes)
        measured = Image.measure(bytes)

        {:ok,
         [
           %{
             "sha256" => sha,
             "width" => measured.width,
             "height" => measured.height,
             "url" => url.(image)
           }
         ]}

      {:error, :not_found} ->
        {:ok, []}

      nil ->
        {:ok, []}

      error ->
        error
    end
  end

  @doc """
  The Release's fetched covers, best source first, each an image with its
  `"source"`: the edition's; with `album: true`, the album's; with `search: true`, the ones `Artwork.Search` found.
  """
  def covers(release_id, opts \\ []) do
    search = Cantella.Artwork.Search.sources()

    wanted =
      cond do
        opts[:search] -> &(&1 in search)
        opts[:album] -> &(&1 in @album)
        true -> &(&1 not in @album and &1 not in search)
      end

    rows(release_id)
    |> Enum.filter(&wanted.(&1.source))
    |> Enum.sort_by(&Enum.find_index(@order, fn s -> s == &1.source end))
    |> Enum.flat_map(fn row -> Enum.map(row.images, &Map.put(&1, "source", row.source)) end)
  end

  @doc "The edition's other images, as the Cover Art Archive lists them: `[%{types, url}]`."
  def extras(release_id) do
    case Repo.get_by(Source, release_id: release_id, source: "musicbrainz") do
      %Source{extras: extras} -> extras
      nil -> []
    end
  end

  defp rows(release_id), do: Repo.all(from s in Source, where: s.release_id == ^release_id)

  @doc "A source's name, for people."
  def name("musicbrainz"), do: "MusicBrainz edition"
  def name("discogs"), do: "Discogs edition"
  def name(source) when source in @album, do: "From the album, not your edition"
  def name("search_musicbrainz"), do: "MusicBrainz"
  def name("search_discogs"), do: "Discogs"
  def name("itunes"), do: "Apple Music"
  def name("deezer"), do: "Deezer"
end
