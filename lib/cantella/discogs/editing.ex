defmodule Cantella.Discogs.Editing do
  @moduledoc false
  # Editor actions: confirm, dismiss, search again, add/unlink/resolve links.

  import Ecto.Query

  alias Cantella.{Authorization, ExternalLink, Repo}
  alias Cantella.Accounts.Scope
  alias Cantella.Catalogue.{Artist, Release}

  alias Cantella.Discogs.{
    API,
    Checklist,
    Candidate,
    Connection,
    Facts,
    Links,
    Queries,
    Search
  }

  @doc "Links an Artist to one of its Candidates."
  def confirm(%Scope{} = scope, candidate_id) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         %Candidate{} = candidate <- Repo.get(Candidate, candidate_id) |> Repo.preload(:search) do
      link_by_user(
        scope,
        candidate.search.artist_id,
        candidate.discogs_id,
        candidate.name,
        :confirmed
      )
    else
      nil -> {:error, :not_found}
      error -> error
    end
  end

  @doc "None of these: the Candidates are rejected and won't be suggested again."
  def dismiss(%Scope{} = scope, artist_id) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         %Search{} = search <- Queries.search_for(artist_id) do
      Repo.transaction(fn ->
        for c <- search.candidates do
          reject_or_insert!("artist", artist_id, c.discogs_id, c.name, scope)
        end

        search |> Ecto.Changeset.change(dismissed_at: DateTime.utc_now()) |> Repo.update!()
      end)

      Connection.broadcast()
    else
      nil -> {:error, :not_found}
      error -> error
    end
  end

  @doc """
  Searches again, by `query` instead of the Artist's name when given.
  """
  def search_again(%Scope{} = scope, artist_id, query) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         :ok <- Connection.connected(),
         %Artist{} = artist <- Repo.get(Artist, artist_id) do
      query = if String.trim(query || "") == "", do: artist.name, else: String.trim(query)

      search =
        case Queries.search_for(artist_id) do
          nil -> %Search{artist_id: artist_id}
          search -> search
        end
        |> Ecto.Changeset.change(query: query, searched_at: nil, dismissed_at: nil)
        |> Repo.insert_or_update!()

      Repo.delete_all(from c in Candidate, where: c.search_id == ^search.id)
      Cantella.Discogs.queue_search(search, query, true)
      Connection.broadcast()
    else
      nil -> {:error, :not_found}
      error -> error
    end
  end

  @doc """
  Links an Artist to a pasted Discogs artist link, such as
  `https://www.discogs.com/artist/123-Shining-2`. Its name comes later.
  """
  def add_artist_link(%Scope{} = scope, artist_id, text) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         :ok <- Connection.connected(),
         [_, id] <- Regex.run(~r{discogs\.com/(?:[^/\s]+/)*artist/(\d+)}, text || "") do
      with {:ok, link} <- link_by_user(scope, artist_id, id, nil, :added) do
        if link.name == nil,
          do:
            Cantella.Discogs.queue(
              %{"task" => "name", "link_id" => link.id},
              "Discogs · name a link"
            )

        {:ok, link}
      end
    else
      nil -> {:error, "That isn't a Discogs artist link."}
      error -> error
    end
  end

  @doc "Links an Artist an Editor added from a Discogs search (#122)."
  def link_added_artist(%Scope{} = scope, artist_id, id, name) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         do: link_by_user(scope, artist_id, id, name, :added)
  end

  defp link_by_user(scope, artist_id, id, name, origin) do
    if Queries.linked("artist", artist_id) do
      {:error, "This Artist is already linked."}
    else
      link =
        case Repo.get_by(ExternalLink, Queries.subject("artist", artist_id) ++ [external_id: id]) do
          nil ->
            Links.insert_link!("artist", artist_id, id, name, :linked, origin, scope.user.id)

          link ->
            link
            |> Ecto.Changeset.change(
              status: :linked,
              origin: origin,
              user_id: scope.user.id,
              name: name || link.name
            )
            |> Repo.update!()
        end

      Links.linked_artist(artist_id)
      Connection.broadcast()
      {:ok, link}
    end
  end

  @doc """
  Links a Release to a pasted Discogs release link, such as
  `https://www.discogs.com/release/2131338-Shining-Blackjazz`.
  """
  def add_release_link(%Scope{} = scope, release_id, text) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         :ok <- Connection.connected(),
         [_, id] <- Regex.run(~r{discogs\.com/(?:[^/\s]+/)*release/(\d+)}, text || "") do
      link_release_by_user(scope, release_id, id, nil, :added)
    else
      nil -> {:error, "That isn't a Discogs release link."}
      error -> error
    end
  end

  @doc false
  # An Editor's link of a Release: its title, Master and Artist come after,
  # from the release itself.
  def link_release_by_user(scope, release_id, id, name, origin) do
    if Queries.linked("release", release_id) do
      {:error, "This Release is already linked."}
    else
      link =
        case Repo.get_by(
               ExternalLink,
               Queries.subject("release", release_id) ++ [external_id: id]
             ) do
          nil ->
            Links.insert_link!("release", release_id, id, name, :linked, origin, scope.user.id)

          link ->
            link
            |> Ecto.Changeset.change(
              status: :linked,
              origin: origin,
              user_id: scope.user.id,
              name: name || link.name
            )
            |> Repo.update!()
        end

      Cantella.Discogs.queue(
        %{"task" => "release_details", "link_id" => link.id},
        "Discogs · read a release"
      )

      Connection.broadcast()
      {:ok, link}
    end
  end

  @doc false
  def release_details(link_id) do
    with %ExternalLink{status: status, subject_type: "release"} = link
         when status in [:linked, :conflict] <- Repo.get(ExternalLink, link_id) do
      case API.get("/releases/#{link.external_id}") do
        {:ok, discogs} ->
          link
          |> Ecto.Changeset.change(
            name: link.name || discogs["title"],
            details:
              Map.merge(link.details, %{
                "master_id" => discogs["master_id"],
                "facts" => Facts.facts(discogs)
              })
          )
          |> Repo.update!()

          # A link only asked for, not in place, gives its facts and nothing else.
          release = if status == :linked, do: Repo.get(Release, link.subject_id)
          release = release && Repo.preload(release, :artist)

          if release,
            do: Links.link_credited_artist(release.artist, discogs["artists"] || [])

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
  # What Discogs says of an Artist a link is about, to show beside it when
  # the tags and the link disagree: real name, profile and other names.
  def artist_details(link_id) do
    with %ExternalLink{subject_type: "artist"} = link <- Repo.get(ExternalLink, link_id),
         {:ok, found} <- API.get("/artists/#{link.external_id}") do
      profile =
        %{
          "name" => found["name"],
          "real_name" => found["realname"],
          "note" => found["profile"] && String.slice(found["profile"], 0, 400),
          "names" =>
            ((found["namevariations"] || []) ++ for(a <- found["aliases"] || [], do: a["name"]))
            |> Enum.uniq()
            |> Enum.take(12)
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

  @doc "Unlinks; the link is remembered as rejected, so nothing makes it again."
  def unlink(%Scope{} = scope, link_id) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         %ExternalLink{status: :linked} = link <- Repo.get(ExternalLink, link_id) do
      link |> Ecto.Changeset.change(status: :rejected, user_id: scope.user.id) |> Repo.update!()
      Connection.broadcast()
    else
      %ExternalLink{} -> :ok
      nil -> {:error, :not_found}
      error -> error
    end
  end

  @doc """
  Settles a conflict: `:use` the link the tags ask for in place of the
  current one, or `:keep` the current one and reject the tags' link.
  """
  def resolve(%Scope{} = scope, link_id, choice) when choice in [:use, :keep] do
    with :ok <- Authorization.authorize(scope, :edit_library),
         %ExternalLink{status: :conflict} = link <- Repo.get(ExternalLink, link_id) do
      Repo.transaction(fn ->
        if choice == :use do
          if current = Queries.linked(link.subject_type, link.subject_id) do
            current
            |> Ecto.Changeset.change(status: :rejected, user_id: scope.user.id)
            |> Repo.update!()
          end

          link |> Ecto.Changeset.change(status: :linked) |> Repo.update!()
          if link.subject_type == "artist", do: Checklist.queue(link.subject_id)
        else
          link
          |> Ecto.Changeset.change(status: :rejected, user_id: scope.user.id)
          |> Repo.update!()
        end
      end)

      Connection.broadcast()
    else
      nil -> {:error, :not_found}
      %ExternalLink{} -> :ok
      error -> error
    end
  end

  @doc false
  def reject_or_insert!(type, subject_id, id, name, scope) do
    case Repo.get_by(ExternalLink, Queries.subject(type, subject_id) ++ [external_id: id]) do
      nil -> Links.insert_link!(type, subject_id, id, name, :rejected, :candidate, scope.user.id)
      %ExternalLink{status: :linked} = link -> link
      link -> link |> Ecto.Changeset.change(status: :rejected) |> Repo.update!()
    end
  end
end
