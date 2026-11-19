defmodule Cantella.Catalogue.ReleaseDetails do
  @moduledoc """
  One version of an album as its source has it (#169), for its page: a
  Discogs release or a MusicBrainz release, fetched when first looked at,
  then kept. `version/2` gives the fields the page shows, the same from
  either source.
  """

  import Ecto.Query

  alias Cantella.{Discogs, MusicBrainz, Repo}

  defmodule Kept do
    @moduledoc false
    use Ecto.Schema

    @primary_key {:key, :string, autogenerate: false}
    schema "release_details" do
      field :data, :map
      timestamps(type: :utc_datetime_usec)
    end
  end

  @doc "A Discogs release as Discogs gives it: `{:ok, map}` or `{:error, reason}`."
  def discogs(id) do
    fetch("discogs:#{id}", fn ->
      if Discogs.configured?(),
        do: Discogs.get("/releases/#{id}"),
        else: {:error, :not_configured}
    end)
  end

  @doc "A MusicBrainz release as MusicBrainz gives it, with its tracks and labels."
  def musicbrainz(mbid) do
    fetch("musicbrainz:#{mbid}", fn ->
      if MusicBrainz.configured?(),
        do: MusicBrainz.get("/release/#{mbid}", inc: "recordings+labels+release-groups"),
        else: {:error, :not_configured}
    end)
  end

  defp fetch(key, get) do
    case Repo.one(from k in Kept, where: k.key == ^key) do
      %Kept{data: data} ->
        {:ok, data}

      nil ->
        with {:ok, data} when is_map(data) <- get.() do
          Repo.insert!(%Kept{key: key, data: data},
            on_conflict: {:replace, [:data, :updated_at]},
            conflict_target: :key
          )

          {:ok, data}
        end
    end
  end

  @doc """
  A version's page fields, from either source: `%{title, artists, year,
  released, country, labels, formats, barcode, notes, thumb, tracks}`,
  each track `%{"disc", "position", "title", "length_ms"}`.
  """
  def version("discogs", data) do
    %{
      title: data["title"],
      artists:
        Enum.map_join(data["artists"] || [], " ", &"#{&1["name"]} #{&1["join"]}") |> String.trim(),
      year: data["year"] not in [nil, 0] && data["year"],
      released: data["released"],
      country: data["country"],
      labels: discogs_labels(data),
      formats:
        for f <- data["formats"] || [] do
          [qty(f["qty"]) <> f["name"] | (f["descriptions"] || []) ++ List.wrap(f["text"])]
          |> Enum.reject(&(&1 in [nil, ""]))
          |> Enum.join(", ")
        end,
      barcode:
        Enum.find_value(data["identifiers"] || [], &(&1["type"] == "Barcode" && &1["value"])),
      notes: data["notes"],
      thumb: discogs_image(data),
      tracks:
        for %{"title" => title} = t <- data["tracklist"] || [], t["type_"] in [nil, "track"] do
          %{
            "disc" => disc(t["position"]),
            "position" => t["position"],
            "title" => title,
            "length_ms" => duration(t["duration"])
          }
        end
    }
  end

  def version("musicbrainz", data) do
    %{
      title: data["title"],
      artists:
        Enum.map_join(data["artist-credit"] || [], "", &"#{&1["name"]}#{&1["joinphrase"]}"),
      year: data["date"] && String.slice(data["date"], 0, 4),
      released: data["date"],
      country: data["country"],
      labels: mb_labels(data),
      formats: mb_formats(data),
      barcode: data["barcode"] not in [nil, ""] && data["barcode"],
      notes: data["disambiguation"] not in [nil, ""] && data["disambiguation"],
      thumb: nil,
      tracks: mb_tracks(data)
    }
  end

  # Its thumbnail, else its primary image, else any.
  defp discogs_image(data) do
    images = data["images"] || []

    (data["thumb"] not in [nil, ""] && data["thumb"]) ||
      Enum.find_value(images, &(&1["type"] == "primary" && (&1["uri150"] || &1["uri"]))) ||
      Enum.find_value(images, &(&1["uri150"] || &1["uri"]))
  end

  defp discogs_labels(data) do
    for l <- data["labels"] || [] do
      [l["name"], l["catno"]] |> Enum.reject(&(&1 in [nil, "", "none"])) |> Enum.join(" ")
    end
  end

  defp mb_labels(data) do
    for l <- data["label-info"] || [] do
      [get_in(l, ["label", "name"]), l["catalog-number"]]
      |> Enum.reject(&is_nil/1)
      |> Enum.join(" ")
    end
  end

  defp mb_formats(data) do
    for m <- data["media"] || [] do
      [m["format"], m["track-count"] && "#{m["track-count"]} tracks"]
      |> Enum.reject(&(&1 in [nil, false]))
      |> Enum.join(", ")
    end
  end

  defp mb_tracks(data) do
    for {m, n} <- Enum.with_index(data["media"] || [], 1), t <- m["tracks"] || [] do
      %{
        "disc" => n,
        "position" => t["number"] || "#{t["position"]}",
        "title" => t["title"],
        "length_ms" => t["length"]
      }
    end
  end

  defp qty(q) when q in [nil, "", "1"], do: ""
  defp qty(q), do: "#{q}×"

  # Discogs positions name the side or disc: "A1", "B2", "1-3", "CD2-4".
  @doc false
  def disc(position) when is_binary(position) do
    case Regex.run(~r/^(?:CD|DVD)?(\d+)[-.]\d+/i, position) do
      [_, n] -> String.to_integer(n)
      nil -> 1
    end
  end

  def disc(_), do: 1

  @doc false
  def duration(text) when is_binary(text) do
    case text |> String.split(":") |> Enum.map(&Integer.parse/1) do
      [{m, ""}, {s, ""}] -> (m * 60 + s) * 1000
      [{h, ""}, {m, ""}, {s, ""}] -> ((h * 60 + m) * 60 + s) * 1000
      _ -> nil
    end
  end

  def duration(_), do: nil
end
