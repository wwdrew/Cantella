defmodule Cantella.Discogs.Links do
  @moduledoc false
  # Linking Releases and Artists from tags and cross-links.

  import Ecto.Query

  alias Cantella.{Catalogue, ExternalLink, Repo}
  alias Cantella.Catalogue.{Artist, Release, TagFields, Track}
  alias Cantella.Discogs.{API, Checklist, Facts, Queries, Worker}
  alias Cantella.Library.AudioFile
  alias Cantella.RateLimit.Lanes

  @source "discogs"
  @various_artists_mbid "89ad4ac3-39f7-470e-963a-56509c546377"
  @topic "discogs"

  @doc """
  The Discogs release ID a Release's present files carry: `{:ok, id}`,
  `:none`, or `:disagree` when files give different ones.
  """
  def tagged_release_id(release_id) do
    Repo.all(
      from f in AudioFile,
        join: t in Track,
        on: f.track_id == t.id,
        where: t.release_id == ^release_id and is_nil(f.missing_since),
        select: f.tags
    )
    |> Enum.map(&TagFields.discogs_release_id/1)
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
    |> case do
      [] -> :none
      [id] -> {:ok, id}
      _ -> :disagree
    end
  end

  @doc false
  def link_release(release_id) do
    with %Release{} = release <- Repo.get(Release, release_id) |> Repo.preload(:artist),
         {:ok, id} <- tagged_release_id(release_id),
         nil <-
           Repo.get_by(ExternalLink, Queries.subject("release", release_id) ++ [external_id: id]) do
      case API.get("/releases/#{id}") do
        {:ok, discogs} ->
          from_tags("release", release.id, id, discogs["title"], %{
            "master_id" => discogs["master_id"],
            "facts" => Facts.facts(discogs)
          })

          link_credited_artist(release.artist, discogs["artists"] || [])
          notify()

        {:error, :not_found} ->
          insert_link!("release", release.id, id, nil, :not_found, :tags)
          :ok

        error ->
          error
      end
    else
      _ -> :ok
    end
  end

  @doc false
  # Links the Release's Artist to the Discogs release's credited artist of
  # the same name, unless that was already looked at.
  def link_credited_artist(nil, _credits), do: :ok
  def link_credited_artist(%Artist{musicbrainz_id: @various_artists_mbid}, _credits), do: :ok

  def link_credited_artist(artist, credits) do
    case Enum.find(credits, &(name_key(&1["name"]) == name_key(artist.name))) do
      %{"id" => id, "name" => name} ->
        unless Repo.get_by(
                 ExternalLink,
                 Queries.subject("artist", artist.id) ++ [external_id: "#{id}"]
               ),
               do: from_tags("artist", artist.id, "#{id}", name)

      nil ->
        :ok
    end
  end

  # Linked, or a conflict when something else already is.
  defp from_tags(type, subject_id, id, name, details \\ %{}) do
    status = if Queries.linked(type, subject_id), do: :conflict, else: :linked
    link = insert_link!(type, subject_id, id, name, status, :tags)
    link = link |> Ecto.Changeset.change(details: details) |> Repo.update!()
    if type == "artist" and status == :linked, do: linked_artist(subject_id)
    link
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

  # A newly linked Artist's Discography, and its MusicBrainz side.
  @doc false
  def linked_artist(artist_id) do
    Checklist.queue(artist_id)
    Cantella.MusicBrainz.Discographies.queue_cross_link(artist_id, "discogs")
  end

  @doc false
  # Links an Artist through MusicBrainz's side, unless it's linked or this
  # artist was turned down. Its name comes later.
  def cross_link_artist(artist_id, id) do
    unless Queries.linked("artist", artist_id) ||
             Repo.get_by(ExternalLink, Queries.subject("artist", artist_id) ++ [external_id: id]) do
      link = insert_link!("artist", artist_id, id, nil, :linked, :crossed)
      queue_name(link.id)
      Checklist.queue(artist_id)
      notify()
    end

    :ok
  end

  @doc """
  How Discogs names compare: without its "(2)" disambiguation, then as
  catalogue names, ignoring punctuation. "Shining (2)" is "Shining".
  Ellipsis and runs of dots are word breaks, so
  "Day...This" and "Day… This" compare equal.
  """
  def name_key(nil), do: ""

  def name_key(name) do
    name
    |> without_disambiguation()
    |> Catalogue.key()
    |> dots_as_spaces()
    |> String.replace(~r/[^\p{L}\p{N}\s]/u, "")
    |> Catalogue.key()
  end

  # Both of these look before running their pattern: few names have either,
  # and checklists compare tens of thousands of titles at a time.
  defp without_disambiguation(name) do
    if String.contains?(name, "("),
      do: String.replace(name, ~r/\s*\(\d+\)\s*$/, ""),
      else: name
  end

  # "Day...This" must not become "daythis": dots between words are spaces.
  defp dots_as_spaces(name) do
    if String.contains?(name, ["..", "…"]),
      do: String.replace(name, ~r/(?:\.{2,}|…)/u, " "),
      else: name
  end

  defp queue_name(link_id) do
    {:ok, _} =
      %{"task" => "name", "link_id" => link_id}
      |> Worker.new(
        meta: %{label: "Discogs · name a link"},
        queue: Lanes.queue(:discogs, %{"task" => "name"})
      )
      |> Oban.insert()

    :ok
  end

  defp notify do
    Cantella.Events.broadcast(@topic, {:discogs, :changed})
    Cantella.Artwork.queue_sources_due()
    :ok
  end
end
