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
  # type, status, and its IDs. Unknown values are left out.
  def facts(release) do
    label_info = List.first(release["label-info"] || []) || %{}
    group = release["release-group"] || %{}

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
      "original_date" => blank(group["first-release-date"]),
      "release_status" => downcase(release["status"]),
      "release_type" => release_type(group),
      "language" => blank(get_in(release, ["text-representation", "language"])),
      "script" => blank(get_in(release, ["text-representation", "script"])),
      "compilation" => if(compilation?(group, release), do: true),
      "release_mbid" => release["id"],
      "release_group_mbid" => group["id"],
      "album_artist_mbid" => credited,
      "album" => release["title"],
      "album_artist" => credit(release["artist-credit"]),
      "album_artist_sort" => sort_credit(release["artist-credit"]),
      "tracks" => tracks(release)
    }
    |> Map.reject(fn {_field, value} -> value in [nil, "", []] end)
  end

  # Picard writes primary + secondary types lowercase, joined with "; ".
  defp release_type(group) do
    types =
      [group["primary-type"] | List.wrap(group["secondary-types"])]
      |> Enum.map(&downcase/1)
      |> Enum.reject(&is_nil/1)

    case types do
      [] -> nil
      list -> Enum.join(list, "; ")
    end
  end

  # Picard sets COMPILATION when the release group is a Compilation, or
  # Various Artists is the only credit.
  @various_artists_mbid "89ad4ac3-39f7-470e-963a-56509c546377"

  defp compilation?(group, release) do
    types = [group["primary-type"] | List.wrap(group["secondary-types"])]

    "Compilation" in types or
      match?(
        [%{"artist" => %{"id" => @various_artists_mbid}}],
        release["artist-credit"]
      )
  end

  defp downcase(nil), do: nil
  defp downcase(text) when is_binary(text), do: String.downcase(text)
  defp downcase(_), do: nil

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

  # Every track, by disc and number on that disc. Medium titles become
  # discsubtitle (Picard). Composer and ISRC come from the recording
  # (work/artist-rels and isrcs) when the release was fetched with
  # recording-level-rels + work-rels + artist-rels + isrcs.
  defp tracks(release) do
    for medium <- release["media"] || [], track <- medium["tracks"] || [] do
      artists = track["artist-credit"] || release["artist-credit"]
      recording = track["recording"] || %{}

      %{
        "disc" => medium["position"] || 1,
        "number" => track["position"],
        "title" => track["title"],
        "discsubtitle" => blank(medium["title"]),
        "artist" => credit(track["artist-credit"]) || credit(release["artist-credit"]),
        "artist_sort" => sort_credit(artists),
        "composer" => composers(recording),
        "isrc" => first_isrc(recording),
        "artist_mbid" => get_in(List.first(artists || []) || %{}, ["artist", "id"]),
        "release_track_mbid" => track["id"],
        "recording_mbid" => recording["id"]
      }
      |> Map.reject(fn {_k, v} -> v in [nil, ""] end)
    end
  end

  # Picard: composers named on the work, else on the recording itself.
  defp composers(recording) do
    from_works =
      for %{"type" => type, "work" => work} <- recording["relations"] || [],
          type in ["performance", "recording of"],
          name <- artist_names(work["relations"], "composer"),
          do: name

    names = Enum.uniq(from_works ++ artist_names(recording["relations"], "composer"))

    case names do
      [] -> nil
      list -> Enum.join(list, "; ")
    end
  end

  defp artist_names(relations, type) do
    for %{"type" => ^type, "artist" => %{"name" => name}} <- relations || [],
        name not in [nil, ""],
        do: name
  end

  defp first_isrc(%{"isrcs" => [isrc | _]}) when is_binary(isrc),
    do: isrc |> String.trim() |> String.upcase()

  defp first_isrc(_), do: nil

  defp blank(nil), do: nil
  defp blank(""), do: nil
  defp blank(text) when is_binary(text), do: String.trim(text)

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
