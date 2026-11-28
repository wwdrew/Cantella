defmodule Cantella.Discogs.ArtistSearch do
  @moduledoc false
  # Running Discogs artist Candidate searches.

  import Ecto.Query

  alias Cantella.{Catalogue, ExternalLink, Repo}
  alias Cantella.Catalogue.Release
  alias Cantella.Discogs.{API, Candidate, Links, Queries, Search}

  @topic "discogs"

  # Cantella's own searches leave out what was rejected; a search an
  # Editor asks for shows it too, listed last.
  @doc false
  def search(search_id, asked) do
    with %Search{} = search <- Repo.get(Search, search_id) |> Repo.preload(:artist),
         nil <- Queries.linked("artist", search.artist_id) do
      rejected = rejected_ids(search.artist_id)

      with {:ok, %{"results" => results}} <-
             API.get("/database/search", q: search.query, type: "artist", per_page: 50),
           results = Enum.reject(results, &(not asked and "#{&1["id"]}" in rejected)),
           {:ok, candidates} <- describe(results, search) do
        Repo.transaction(fn ->
          Repo.delete_all(from c in Candidate, where: c.search_id == ^search.id)

          candidates
          |> Enum.with_index()
          |> Enum.sort_by(fn {c, i} -> {c.discogs_id in rejected, -c.overlap, i} end)
          |> Enum.with_index()
          |> Enum.each(fn {{c, _}, position} ->
            Repo.insert!(%{c | search_id: search.id, position: position})
          end)

          search |> Ecto.Changeset.change(searched_at: DateTime.utc_now()) |> Repo.update!()
        end)

        notify()
      end
    else
      %ExternalLink{} = _linked ->
        Repo.update_all(from(s in Search, where: s.id == ^search_id),
          set: [searched_at: DateTime.utc_now()]
        )

        :ok

      nil ->
        :ok
    end
  end

  # The five results to offer, each with its profile and how many of the
  # Artist's Release titles it has. Every result is ranked before any is
  # looked at closely, since the right artist can be far down a common
  # name's results (Discogs lists "FOE (8)" ninth for "Foe"). Titles are
  # looked up once each, covering every result: Discogs names a release
  # "Shining (2) - Blackjazz", so the credited name says which Shining it's
  # by.
  defp describe(results, search) do
    titles =
      Repo.all(from r in Release, where: r.artist_id == ^search.artist_id, select: r.title)
      |> Enum.uniq_by(&Links.name_key/1)

    with {:ok, credited} <- credited_titles(titles, search.query) do
      overlap = fn name ->
        Enum.count(titles, &MapSet.member?(credited, {key(name), Links.name_key(&1)}))
      end

      results
      |> Enum.with_index()
      |> Enum.sort_by(fn {result, index} -> {-overlap.(result["title"] || ""), index} end)
      |> Enum.take(5)
      |> Enum.map(&elem(&1, 0))
      |> Enum.reduce_while({:ok, []}, fn result, {:ok, acc} ->
        case API.get("/artists/#{result["id"]}") do
          {:ok, details} ->
            name = details["name"] || result["title"]

            candidate = %Candidate{
              discogs_id: "#{result["id"]}",
              name: name,
              profile: profile(details["profile"]),
              image_url: image(result["thumb"]) || image(result["cover_image"]),
              overlap: overlap.(name)
            }

            {:cont, {:ok, acc ++ [candidate]}}

          {:error, :not_found} ->
            {:cont, {:ok, acc}}

          error ->
            {:halt, error}
        end
      end)
    end
  end

  # {credited artist, title} for every Discogs release or master matching
  # one of `titles` by an artist matching `query`.
  defp credited_titles(titles, query) do
    Enum.reduce_while(titles, {:ok, MapSet.new()}, fn title, {:ok, acc} ->
      case API.get("/database/search", release_title: title, artist: query, per_page: 50) do
        {:ok, %{"results" => results}} ->
          found =
            for %{"type" => type, "title" => full} <- results,
                type in ["master", "release"],
                [artist, title] <- [String.split(full, " - ", parts: 2)],
                do: {key(artist), Links.name_key(title)}

          {:cont, {:ok, MapSet.union(acc, MapSet.new(found))}}

        {:ok, _other} ->
          {:cont, {:ok, acc}}

        error ->
          {:halt, error}
      end
    end)
  end

  defp key(name), do: Catalogue.key(name)

  # Discogs markup: [a=Name] and [l=Label] keep their names; [a123] goes.
  defp profile(nil), do: nil

  defp profile(text) do
    text
    |> String.replace(~r/\[[a-z]=([^\]]+)\]/, "\\1")
    |> String.replace(~r/\[\/?[a-z]*\d*\]/, "")
    |> String.split()
    |> Enum.join(" ")
    |> String.slice(0, 280)
    |> case do
      "" -> nil
      text -> text
    end
  end

  @doc false
  def image(url) when is_binary(url) and url != "" do
    unless String.ends_with?(url, "spacer.gif"), do: url
  end

  def image(_), do: nil

  @doc false
  def name_link(link_id) do
    with %ExternalLink{status: :linked, name: nil} = link <- Repo.get(ExternalLink, link_id) do
      case API.get("/artists/#{link.external_id}") do
        {:ok, %{"name" => name}} ->
          link |> Ecto.Changeset.change(name: name) |> Repo.update!()
          notify()

        {:error, :not_found} ->
          link |> Ecto.Changeset.change(status: :not_found) |> Repo.update!()
          notify()

        error ->
          error
      end
    else
      _ -> :ok
    end
  end

  defp rejected_ids(artist_id),
    do:
      Repo.all(
        from l in ExternalLink,
          where: ^Queries.subject("artist", artist_id),
          where: l.status in [:rejected, :not_found],
          select: l.external_id
      )

  defp notify do
    Cantella.Events.broadcast(@topic, {:discogs, :changed})
    Cantella.Artwork.queue_sources_due()
    :ok
  end
end
