defmodule CantellaWeb.EventHandlers.Discogs do
  @moduledoc """
  What a page does with the Discogs events its components send: each
  `handle/3` runs one against the context with the Scope, and answers what to
  flash, `{:info | :error, message}`.
  """

  alias Cantella.Discogs
  alias Cantella.Discogs.{Checklist, Completionist}

  @doc "Handles the Discogs events these components send, for any page."
  def handle("discogs-unlink", %{"id" => id}, scope),
    do: result(Discogs.unlink(scope, id), "Unlinked from Discogs.")

  def handle("discogs-resolve", %{"id" => id, "choice" => "use"}, scope),
    do: result(Discogs.resolve(scope, id, :use), "Now linked as your tags say.")

  def handle("discogs-resolve", %{"id" => id, "choice" => "keep"}, scope),
    do: result(Discogs.resolve(scope, id, :keep), "Kept the current link.")

  def handle("discogs-confirm", %{"id" => id}, scope),
    do: result(Discogs.confirm(scope, id), "Linked to Discogs.")

  def handle("discogs-dismiss", %{"artist" => id}, scope),
    do: result(Discogs.dismiss(scope, id), "None of these, then. They won't be suggested again.")

  def handle("discogs-search", %{"artist" => id, "query" => query}, scope),
    do: result(Discogs.search_again(scope, id, query), "Searching Discogs.")

  def handle("discogs-add", %{"artist" => id, "url" => url}, scope),
    do: result(Discogs.add_artist_link(scope, id, url), "Linked to Discogs.")

  def handle(
        "discogs-completionist",
        %{"level" => level, "subject" => subject, "choice" => value},
        scope
      )
      when level in ["artist", "master"] and value in ["on", "off", "inherit"] do
    result(
      Completionist.set(
        scope,
        String.to_existing_atom(level),
        subject,
        String.to_existing_atom(value)
      ),
      "Saved for you."
    )
  end

  def handle("discogs-refresh", %{"artist" => id}, scope),
    do: result(Checklist.refresh_now(scope, id), "Refreshing.")

  def handle("discogs-match", %{"release" => id, "item" => item}, scope) do
    case String.split(item, ":", parts: 2) do
      [type, discogs_id] when type in ["master", "release", "release-group"] ->
        result(Checklist.match(scope, id, {type, discogs_id}), "Matched.")

      _ ->
        {:error, "Choose what it matches first."}
    end
  end

  def handle("discogs-not-on-discogs", %{"release" => id}, scope),
    do: result(Checklist.match(scope, id, nil), "Noted: not on Discogs.")

  def handle(
        "discogs-not-interested",
        %{"type" => type, "id" => id, "skip" => skip},
        scope
      )
      when type in ["master", "release", "release-group", "mb-release"],
      do:
        result(
          Checklist.not_interested(scope, {type, id}, skip == "true"),
          if(skip == "true", do: "Not interested. It won't count.", else: "Counted again.")
        )

  defp result(:ok, message), do: {:info, message}
  defp result({:ok, _}, message), do: {:info, message}
  defp result({:error, :unauthorized}, _), do: {:error, "You can't change Discogs links."}
  defp result({:error, message}, _) when is_binary(message), do: {:error, message}
  defp result({:error, _}, _), do: {:error, "That didn't work. Try again."}
end
