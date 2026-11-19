defmodule Cantella.Catalogue.Tracklists do
  @moduledoc """
  The tracks of an album from an artist's Discography that isn't in the
  library (#169): from Discogs, its Master's main release (or the release
  itself); otherwise from MusicBrainz, one of the release group's official
  releases. Fetched the first time the album's page is opened, then kept.
  """

  import Ecto.Query

  alias Cantella.{MusicBrainz, Repo}

  defmodule Tracklist do
    @moduledoc false
    use Ecto.Schema

    @primary_key {:key, :string, autogenerate: false}
    schema "tracklists" do
      field :tracks, {:array, :map}, default: []
      timestamps(type: :utc_datetime_usec)
    end
  end

  @doc """
  A Discography item's tracks, `[%{"disc", "position", "title",
  "length_ms"}]`, from what's kept or else fetched: `{:ok, tracks}` or
  `{:error, reason}`. `item` is a `Cantella.Discogs.Item` (or a release
  group in its shape); `keys` its entry's `{type, id}` keys.
  """
  def for_item(item, keys) do
    sources =
      [
        if(item.item_type == "master" and item.main_release_id,
          do: {"discogs:release:#{item.main_release_id}", fn -> discogs(item.main_release_id) end}
        ),
        if(item.item_type == "release",
          do: {"discogs:release:#{item.discogs_id}", fn -> discogs(item.discogs_id) end}
        )
      ] ++
        for {"release-group", mbid} <- keys,
            do: {"musicbrainz:release-group:#{mbid}", fn -> musicbrainz(mbid) end}

    # Each source in turn, stopping at a list with track lengths; else the
    # first with tracks; else why there's none.
    results =
      sources
      |> Enum.reject(&is_nil/1)
      |> Enum.reduce_while([], fn {key, fetch}, acc ->
        result = kept(key) || fetched(key, fetch)
        if timed?(result), do: {:halt, [result | acc]}, else: {:cont, [result | acc]}
      end)
      |> Enum.reverse()

    Enum.find(results, &timed?/1) || Enum.find(results, &match?({:ok, [_ | _]}, &1)) ||
      Enum.find(results, {:error, :none}, &match?({:error, _}, &1))
  end

  defp timed?({:ok, [_ | _] = tracks}), do: Enum.any?(tracks, &is_integer(&1["length_ms"]))
  defp timed?(_result), do: false

  defp kept(key) do
    case Repo.one(from t in Tracklist, where: t.key == ^key) do
      %Tracklist{tracks: tracks} -> {:ok, tracks}
      nil -> nil
    end
  end

  defp fetched(key, fetch) do
    with {:ok, tracks} <- fetch.() do
      Repo.insert!(%Tracklist{key: key, tracks: tracks},
        on_conflict: {:replace, [:tracks, :updated_at]},
        conflict_target: :key
      )

      {:ok, tracks}
    end
  end

  defp discogs(release_id) do
    with {:ok, data} <- Cantella.Catalogue.ReleaseDetails.discogs(release_id) do
      {:ok, Cantella.Catalogue.ReleaseDetails.version("discogs", data).tracks}
    end
  end

  # Official releases first, the earliest; its media's tracks in order.
  defp musicbrainz(mbid) do
    if MusicBrainz.configured?() do
      with {:ok, %{"releases" => [_ | _] = releases}} <-
             MusicBrainz.get("/release",
               "release-group": mbid,
               status: "official",
               inc: "recordings",
               limit: 5
             ) do
        release = Enum.min_by(releases, &(&1["date"] || "9999"))

        tracks =
          for {medium, n} <- Enum.with_index(release["media"] || [], 1),
              track <- medium["tracks"] || [] do
            %{
              "disc" => n,
              "position" => track["number"] || "#{track["position"]}",
              "title" => track["title"],
              "length_ms" => track["length"]
            }
          end

        {:ok, tracks}
      else
        {:ok, _none} -> {:ok, []}
        error -> error
      end
    else
      {:error, :not_configured}
    end
  end
end
