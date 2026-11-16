defmodule SongOrbit.Artwork.Sources do
  @moduledoc """
  Edition-exact covers (#64, decisions 5, 6 and 13): the front cover of a
  Release's linked MusicBrainz release, from the Cover Art Archive, and of
  its linked Discogs release. Only ever from a hard link (ADR-0008).
  Fetched when a Release is checked, kept in the `Store`, and fetched
  again when the link changes or a month has passed.
  """

  import Ecto.Query

  alias SongOrbit.{Discogs, MusicBrainz, Repo}
  alias SongOrbit.Artwork.{Client, Image, Source, Store}

  @stale_after_days 30

  # The Cover Art Archive first: its fronts are clean digital covers, where
  # a Discogs first image is often a photo of a sleeve (decision 6).
  @order ["musicbrainz", "discogs"]

  @doc "The Release's edition links SongOrbit can fetch covers through: `[{source, external_id}]`."
  def links(release_id) do
    [
      MusicBrainz.configured?() && MusicBrainz.linked("release", release_id) &&
        {"musicbrainz", MusicBrainz.linked("release", release_id).external_id},
      Discogs.configured?() && Discogs.linked("release", release_id) &&
        {"discogs", Discogs.linked("release", release_id).external_id}
    ]
    |> Enum.filter(&is_tuple/1)
  end

  @doc "Whether the Release's covers need fetching: a link without a fresh, matching answer."
  def due?(release_id) do
    links = links(release_id)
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
    links = links(release_id)

    Repo.delete_all(
      from s in Source,
        where: s.release_id == ^release_id and s.source not in ^Enum.map(links, &elem(&1, 0))
    )

    Enum.reduce_while(links, :ok, fn {source, id}, :ok ->
      case fetch(source, id) do
        {:ok, images} ->
          now = DateTime.utc_now(:second)

          Repo.insert!(
            %Source{
              release_id: release_id,
              source: source,
              external_id: id,
              images: images,
              fetched_at: now
            },
            on_conflict: [
              set: [external_id: id, images: images, fetched_at: now, updated_at: now]
            ],
            conflict_target: [:release_id, :source]
          )

          {:cont, :ok}

        {:error, _} = error ->
          {:halt, error}
      end
    end)
  end

  defp fetch("musicbrainz", mbid) do
    case Client.cover_art(mbid) do
      {:ok, %{"images" => images}} ->
        images
        |> Enum.find(&(&1["front"] == true))
        |> download(& &1["image"])

      {:ok, _} ->
        {:ok, []}

      {:error, :not_found} ->
        {:ok, []}

      error ->
        error
    end
  end

  defp fetch("discogs", id) do
    case Discogs.get("/releases/#{id}") do
      {:ok, release} ->
        images = release["images"] || []

        (Enum.find(images, &(&1["type"] == "primary")) || List.first(images))
        |> download(& &1["uri"])

      {:error, :not_found} ->
        {:ok, []}

      error ->
        error
    end
  end

  defp download(nil, _url), do: {:ok, []}

  defp download(image, url) do
    case url.(image) && Client.download(url.(image)) do
      {:ok, bytes} ->
        sha = Store.put(bytes)
        SongOrbit.Catalogue.Artwork.store(bytes)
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

  @doc "The Release's fetched edition covers, best source first: `[%{\"source\" => ...} | image]`."
  def covers(release_id) do
    rows(release_id)
    |> Enum.sort_by(&Enum.find_index(@order, fn s -> s == &1.source end))
    |> Enum.flat_map(fn row -> Enum.map(row.images, &Map.put(&1, "source", row.source)) end)
  end

  defp rows(release_id), do: Repo.all(from s in Source, where: s.release_id == ^release_id)

  @doc "A source's name, for people."
  def name("musicbrainz"), do: "MusicBrainz edition"
  def name("discogs"), do: "Discogs edition"
end
