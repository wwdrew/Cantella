defmodule Cantella.Acquisition.AddArtist do
  @moduledoc """
  Add Artist (#122, decision 4), as Lidarr's: an artist found by name on
  Discogs and MusicBrainz, added with nothing in the library yet. It's
  linked to the source it was picked from, so its Discography is
  fetched, and linked through to the other source as any Artist is. What
  of theirs is Wanted is chosen as it's added.

  An artist already in the library (linked to the same entry, or of the
  same name with no link yet) is that Artist, not a second one.
  """

  import Ecto.Query

  alias Cantella.{Authorization, Catalogue, Discogs, ExternalLink, MusicBrainz, Repo}
  alias Cantella.Accounts.Scope
  alias Cantella.Acquisition.Wanting
  alias Cantella.Catalogue.Artist

  @doc """
  Artists named like `name` on each source that's connected: `%{discogs:
  [entry], musicbrainz: [entry], problems: %{source => why}}`, an entry
  being `%{source, id, name, detail, image, artist_id}`, `artist_id` the
  Artist it already is. A source that couldn't answer has no entries and a
  problem: `:not_connected`, or `:unavailable` when asking it failed.
  """
  def search(%Scope{} = scope, name) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      name = String.trim(name || "")

      if name == "" do
        {:ok, %{discogs: [], musicbrainz: [], problems: %{}}}
      else
        found = %{discogs: discogs(name), musicbrainz: musicbrainz(name)}

        problems =
          for {source, {:error, why}} <- found, into: %{}, do: {source, why}

        entries =
          Map.new(found, fn
            {source, {:ok, entries}} -> {source, mark_known(entries)}
            {source, {:error, _why}} -> {source, []}
          end)

        {:ok, Map.put(entries, :problems, problems)}
      end
    end
  end

  defp discogs(name) do
    with {:configured, true} <- {:configured, Discogs.configured?()},
         {:ok, %{"results" => results}} <-
           Discogs.get("/database/search", q: name, type: "artist", per_page: 10) do
      {:ok,
       for result <- results do
         %{
           source: "discogs",
           id: to_string(result["id"]),
           name: result["title"],
           detail: nil,
           image: Discogs.image(result["cover_image"]) || Discogs.image(result["thumb"]),
           artist_id: nil
         }
       end}
    else
      {:configured, false} -> {:error, :not_connected}
      _ -> {:error, :unavailable}
    end
  end

  defp musicbrainz(name) do
    with {:configured, true} <- {:configured, MusicBrainz.configured?()},
         {:ok, %{"artists" => artists}} <- MusicBrainz.get("/artist", query: name, limit: 10) do
      {:ok,
       for artist <- artists do
         span = artist["life-span"] || %{}

         detail =
           [
             artist["disambiguation"],
             artist["type"],
             artist["country"],
             case {span["begin"], span["end"]} do
               {nil, _} -> nil
               {from, nil} -> "from #{String.slice(from, 0, 4)}"
               {from, to} -> "#{String.slice(from, 0, 4)}–#{String.slice(to, 0, 4)}"
             end
           ]
           |> Enum.reject(&(&1 in [nil, ""]))
           |> Enum.join(" · ")

         %{
           source: "musicbrainz",
           id: artist["id"],
           name: artist["name"],
           detail: detail,
           image: nil,
           artist_id: nil
         }
       end}
    else
      {:configured, false} -> {:error, :not_connected}
      _ -> {:error, :unavailable}
    end
  end

  defp mark_known(entries) do
    linked =
      Repo.all(
        from l in ExternalLink,
          where:
            l.subject_type == "artist" and l.status == :linked and
              l.external_id in ^Enum.map(entries, & &1.id),
          select: {{l.source, l.external_id}, l.subject_id}
      )
      |> Map.new()

    Enum.map(entries, &%{&1 | artist_id: linked[{&1.source, &1.id}]})
  end

  @doc """
  Adds an artist from a search, and wants what `wanted_mode` says once
  their Discography arrives. Returns the Artist.
  """
  def add(%Scope{} = scope, %{source: source, id: id, name: name}, wanted_mode \\ "all")
      when source in ["discogs", "musicbrainz"] do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      artist = existing(source, id) || existing_name(name) || create(scope, name)

      unless linked?(source, artist.id) do
        case source do
          "discogs" -> Discogs.link_added_artist(scope, artist.id, id, name)
          "musicbrainz" -> MusicBrainz.link_added_artist(scope, artist.id, id, name)
        end
      end

      :ok = Wanting.set_artist(scope, artist.id, %{"wanted_mode" => wanted_mode})
      {:ok, artist}
    end
  end

  defp existing(source, id) do
    Repo.one(
      from a in Artist,
        join: l in ExternalLink,
        on: l.subject_type == "artist" and l.subject_id == a.id,
        where: l.source == ^source and l.external_id == ^id and l.status == :linked,
        limit: 1
    )
  end

  # One of the same name not linked to this source yet.
  defp existing_name(name) do
    Repo.get_by(Artist, name_key: Catalogue.key(plain(name)))
  end

  defp linked?(source, artist_id) do
    case source do
      "discogs" -> Discogs.linked("artist", artist_id) != nil
      "musicbrainz" -> MusicBrainz.linked("artist", artist_id) != nil
    end
  end

  defp create(scope, name) do
    name = plain(name)

    Repo.insert!(%Artist{
      name: name,
      name_key: Catalogue.key(name),
      added_at: DateTime.utc_now(:second),
      added_by_id: scope.user.id
    })
  end

  # Discogs tells same-named artists apart as "Shining (2)".
  defp plain(name), do: String.replace(name, ~r/\s+\(\d+\)$/, "")

  @doc "Removes an added Artist that still has nothing in the library."
  def remove(%Scope{} = scope, %Artist{added_at: %DateTime{}} = artist) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      artist = Repo.preload(artist, :releases)

      if artist.releases == [] do
        Repo.delete!(artist)
        Catalogue.remove_orphans!()
        :ok
      else
        {:error, "It has Releases in the library now."}
      end
    end
  end
end
