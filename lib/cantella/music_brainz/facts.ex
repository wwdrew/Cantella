defmodule Cantella.MusicBrainz.Facts do
  @moduledoc false
  # What MusicBrainz says of a release, as standard tags hold it.

  @doc false
  # What a link keeps of a MusicBrainz release: its facts, and the Discogs
  # release it names.
  def details(release) do
    %{"facts" => facts(release), "discogs_release_id" => discogs_release_id(release)}
    |> Map.reject(fn {_key, value} -> is_nil(value) end)
  end

  @doc false
  # What a MusicBrainz release says of a Release, as standard tags hold
  # it: its first label and catalogue number, barcode, media, country,
  # and its IDs. Unknown values are left out.
  def facts(release) do
    label_info = List.first(release["label-info"] || []) || %{}

    credited =
      case release["artist-credit"] do
        [%{"artist" => %{"id" => id}}] -> id
        _ -> nil
      end

    %{
      "label" => get_in(label_info, ["label", "name"]),
      "catalog_number" =>
        if(String.downcase(label_info["catalog-number"] || "[none]") != "[none]",
          do: label_info["catalog-number"]
        ),
      "barcode" => release["barcode"],
      "media" => (release["media"] || []) |> Enum.map(& &1["format"]) |> Enum.find(& &1),
      "country" => release["country"],
      "date" => release["date"],
      "release_mbid" => release["id"],
      "release_group_mbid" => get_in(release, ["release-group", "id"]),
      "album_artist_mbid" => credited,
      "album" => release["title"],
      "album_artist" => credit(release["artist-credit"]),
      "album_artist_sort" => sort_credit(release["artist-credit"]),
      "tracks" => tracks(release)
    }
    |> Map.reject(fn {_field, value} -> value in [nil, "", []] end)
  end

  # An artist credit as a tag gives it: each credited name and its join.
  defp credit(nil), do: nil
  defp credit([]), do: nil

  defp credit(credits),
    do:
      Enum.map_join(
        credits,
        &((&1["name"] || get_in(&1, ["artist", "name"])) <> (&1["joinphrase"] || ""))
      )

  # Sort names as tags hold them: each artist's sort-name and its join.
  defp sort_credit(nil), do: nil
  defp sort_credit([]), do: nil

  defp sort_credit(credits) do
    value =
      Enum.map_join(
        credits,
        &((get_in(&1, ["artist", "sort-name"]) ||
             &1["name"] ||
             get_in(&1, ["artist", "name"]) ||
             "") <> (&1["joinphrase"] || ""))
      )

    if value == "", do: nil, else: value
  end

  # Every track, by disc and number on that disc.
  defp tracks(release) do
    for medium <- release["media"] || [], track <- medium["tracks"] || [] do
      artists = track["artist-credit"] || release["artist-credit"]

      %{
        "disc" => medium["position"] || 1,
        "number" => track["position"],
        "title" => track["title"],
        "artist" => credit(track["artist-credit"]) || credit(release["artist-credit"]),
        "artist_sort" => sort_credit(artists),
        "artist_mbid" => get_in(List.first(artists || []) || %{}, ["artist", "id"]),
        "release_track_mbid" => track["id"],
        "recording_mbid" => get_in(track, ["recording", "id"])
      }
      |> Map.reject(fn {_k, v} -> v in [nil, ""] end)
    end
  end

  defp discogs_release_id(release) do
    Enum.find_value(release["relations"] || [], fn
      %{"type" => "discogs", "url" => %{"resource" => url}} ->
        case Regex.run(~r{discogs\.com/release/(\d+)}, url) do
          [_, id] -> id
          nil -> nil
        end

      _ ->
        nil
    end)
  end
end
