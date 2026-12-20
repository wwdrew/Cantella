defmodule Cantella.MusicBrainz.Links do
  @moduledoc false
  # Link Releases and Artists from MusicBrainz IDs in tags or by Editors.

  alias Cantella.{Authorization, ExternalLink, Repo}
  alias Cantella.Accounts.Scope
  alias Cantella.Catalogue.{Artist, Release}
  alias Cantella.MusicBrainz.{Connection, Discographies, Facts, Queries}

  @source "musicbrainz"
  @various_artists_mbid "89ad4ac3-39f7-470e-963a-56509c546377"
  @release_inc "labels+release-groups+media+artist-credits+url-rels+recordings+recording-level-rels+work-rels+artist-rels+isrcs"

  @doc false
  def link_release(release_id) do
    with %Release{musicbrainz_id: mbid} = release when is_binary(mbid) <-
           Repo.get(Release, release_id) |> Repo.preload(:artist),
         nil <- Repo.get_by(ExternalLink, subject("release", release_id) ++ [external_id: mbid]) do
      case Cantella.MusicBrainz.get("/release/#{mbid}", inc: @release_inc) do
        {:ok, found} ->
          from_tags("release", release.id, mbid, found["title"], Facts.details(found))
          link_credited_artist(release.artist, found["artist-credit"] || [])
          Connection.broadcast()

        {:error, :not_found} ->
          insert_link!("release", release.id, mbid, nil, :not_found, :tags)
          :ok

        error ->
          error
      end
    else
      _ -> :ok
    end
  end

  def link_credited_artist(nil, _credits), do: :ok
  def link_credited_artist(%Artist{musicbrainz_id: @various_artists_mbid}, _credits), do: :ok

  def link_credited_artist(artist, credits) do
    case Enum.find(
           credits,
           &(Cantella.Catalogue.key(&1["name"] || get_in(&1, ["artist", "name"])) ==
               Cantella.Catalogue.key(artist.name))
         ) do
      %{"artist" => %{"id" => id, "name" => name}} ->
        unless Repo.get_by(ExternalLink, subject("artist", artist.id) ++ [external_id: id]),
          do: from_tags("artist", artist.id, id, name)

        :ok

      _ ->
        :ok
    end
  end

  # Linked, or a conflict when something else already is.
  @doc false
  def from_tags(type, subject_id, id, name, details \\ %{}) do
    status = if Queries.linked(type, subject_id), do: :conflict, else: :linked
    link = insert_link!(type, subject_id, id, name, status, :tags)

    if type == "artist" and status == :linked do
      Discographies.queue(subject_id)
      Discographies.queue_cross_link(subject_id, @source)
    end

    link |> Ecto.Changeset.change(details: details) |> Repo.update!()
  end

  @doc "Links an Artist an Editor added from a MusicBrainz search (#122)."
  def link_added_artist(%Scope{} = scope, artist_id, mbid, name) do
    with :ok <- Authorization.authorize(scope, :edit_library) do
      link = insert_link!("artist", artist_id, mbid, name, :linked, :added, scope.user.id)
      Discographies.queue(artist_id)
      Discographies.queue_cross_link(artist_id, @source)
      Connection.broadcast()
      {:ok, link}
    end
  end

  @doc false
  # Links an Artist through Discogs's side, unless it's linked or this
  # artist was turned down.
  def cross_link_artist(artist_id, mbid, name) do
    unless Queries.linked("artist", artist_id) ||
             Repo.get_by(ExternalLink, subject("artist", artist_id) ++ [external_id: mbid]) do
      insert_link!("artist", artist_id, mbid, name, :linked, :crossed)
      Discographies.queue(artist_id)
      Connection.broadcast()
    end

    :ok
  end

  @doc false
  def insert_link!(type, subject_id, id, name, status, origin, user_id \\ nil) do
    Repo.insert!(%ExternalLink{
      subject_type: type,
      subject_id: subject_id,
      source: @source,
      external_id: id,
      name: name,
      status: status,
      origin: origin,
      user_id: user_id
    })
  end

  @doc false
  def release_details(link_id) do
    with %ExternalLink{status: status, subject_type: "release"} = link
         when status in [:linked, :conflict] <- Repo.get(ExternalLink, link_id) do
      case Cantella.MusicBrainz.get("/release/#{link.external_id}", inc: @release_inc) do
        {:ok, found} ->
          link
          |> Ecto.Changeset.change(
            name: link.name || found["title"],
            details: Map.merge(link.details, Facts.details(found))
          )
          |> Repo.update!()

          # A link only asked for, not in place, gives its facts and nothing else.
          if status == :linked do
            release = Repo.get(Release, link.subject_id) |> Repo.preload(:artist)
            if release, do: link_credited_artist(release.artist, found["artist-credit"] || [])
          end

          Connection.broadcast()

        {:error, :not_found} when status == :linked ->
          link |> Ecto.Changeset.change(status: :not_found) |> Repo.update!()
          Connection.broadcast()

        {:error, :not_found} ->
          Connection.broadcast()

        error ->
          error
      end
    else
      _ -> :ok
    end
  end

  @doc false
  # What MusicBrainz says of an Artist a link is about, to show beside it
  # when the tags and the link disagree: kind, country, a note telling
  # namesakes apart, and the other names it goes by.
  def artist_details(link_id) do
    with %ExternalLink{subject_type: "artist"} = link <- Repo.get(ExternalLink, link_id),
         {:ok, found} <- Cantella.MusicBrainz.get("/artist/#{link.external_id}", inc: "aliases") do
      profile =
        %{
          # The page that answered: MusicBrainz serves a merged artist's old
          # ID from the page it was merged into.
          "id" => found["id"],
          "name" => found["name"],
          "type" => found["type"],
          "country" => get_in(found, ["area", "name"]) || found["country"],
          "note" => blank(found["disambiguation"]),
          "since" => get_in(found, ["life-span", "begin"]),
          "names" => for(a <- found["aliases"] || [], do: a["name"]) |> Enum.uniq()
        }
        |> Map.reject(fn {_k, v} -> v in [nil, "", []] end)

      link
      |> Ecto.Changeset.change(details: Map.put(link.details, "profile", profile))
      |> Repo.update!()

      Connection.broadcast()
    else
      _ -> :ok
    end
  end

  defp blank(text) when text in [nil, ""], do: nil
  defp blank(text), do: text

  @doc false
  def subject(type, id), do: [subject_type: type, subject_id: id, source: @source]
end
