defmodule Cantella.MusicBrainz.Editing do
  @moduledoc false
  # Editor actions: add/unlink/resolve MusicBrainz links.

  alias Cantella.{Authorization, ExternalLink, Repo}
  alias Cantella.Accounts.Scope
  alias Cantella.MusicBrainz.Connection

  @doc """
  Links a Release to a pasted MusicBrainz release link, such as
  `https://musicbrainz.org/release/09607242-9d17-3800-99f9-dd1933b49121`.
  """
  def add_release_link(%Scope{} = scope, release_id, text) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         :ok <- Connection.connected(),
         [_, id] <- Regex.run(~r"musicbrainz\.org/release/([0-9a-f-]{36})", text || "") do
      link_release_by_user(scope, release_id, id, nil, :added)
    else
      nil -> {:error, "That isn't a MusicBrainz release link."}
      error -> error
    end
  end

  @doc false
  # An Editor's link of a Release: what MusicBrainz says of it comes after.
  def link_release_by_user(scope, release_id, id, name, origin) do
    if Cantella.MusicBrainz.linked("release", release_id) do
      {:error, "This Release is already linked."}
    else
      link =
        case Repo.get_by(
               ExternalLink,
               Cantella.MusicBrainz.subject("release", release_id) ++ [external_id: id]
             ) do
          nil ->
            Cantella.MusicBrainz.insert_link!(
              "release",
              release_id,
              id,
              name,
              :linked,
              origin,
              scope.user.id
            )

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

      Cantella.MusicBrainz.queue(
        %{"task" => "release_details", "link_id" => link.id},
        "MusicBrainz · read a release"
      )

      Connection.broadcast()
      {:ok, link}
    end
  end

  @doc "Unlinks; the link is remembered as rejected, so nothing makes it again."
  def unlink(%Scope{} = scope, link_id) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         %ExternalLink{status: :linked, source: "musicbrainz"} = link <-
           Repo.get(ExternalLink, link_id) do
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
         %ExternalLink{status: :conflict, source: "musicbrainz"} = link <-
           Repo.get(ExternalLink, link_id) do
      Repo.transaction(fn ->
        if choice == :use do
          if current = Cantella.MusicBrainz.linked(link.subject_type, link.subject_id) do
            current
            |> Ecto.Changeset.change(status: :rejected, user_id: scope.user.id)
            |> Repo.update!()
          end

          link |> Ecto.Changeset.change(status: :linked) |> Repo.update!()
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
    case Repo.get_by(
           ExternalLink,
           Cantella.MusicBrainz.subject(type, subject_id) ++ [external_id: id]
         ) do
      nil ->
        Cantella.MusicBrainz.insert_link!(
          type,
          subject_id,
          id,
          name,
          :rejected,
          :candidate,
          scope.user.id
        )

      %ExternalLink{status: :linked} = link ->
        link

      link ->
        link |> Ecto.Changeset.change(status: :rejected) |> Repo.update!()
    end
  end
end
