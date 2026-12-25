defmodule CantellaWeb.EventHandlers.Edition do
  @moduledoc """
  What a page does with the Edition events its components send: each
  `handle/3` runs one against the context with the Scope, and answers what to
  flash, `{:info | :error, message}`.
  """

  alias Cantella.{Discogs, Editions, MusicBrainz}

  @doc "Handles the events the edition picker sends, for any page."
  def handle("edition-choose", %{"id" => id}, scope),
    do: result(Editions.choose(scope, id), "Linked.")

  def handle("edition-dismiss", %{"release" => id, "source" => source}, scope)
      when source in ["discogs", "musicbrainz"] do
    message =
      case Editions.search_for(id, source) do
        %{candidates: []} -> "Dismissed. It won't wait in Needs attention."
        _ -> "None of these, then. They won't be suggested again."
      end

    result(Editions.dismiss(scope, id, source), message)
  end

  def handle(
        "edition-search",
        %{"release" => id, "source" => source} = params,
        scope
      )
      when source in ["discogs", "musicbrainz"],
      do:
        result(
          Editions.search_again(scope, id, source, params["query"]),
          "Searching #{Editions.source_name(source)}."
        )

  def handle(
        "edition-add",
        %{"release" => id, "url" => url, "source" => "discogs"},
        scope
      ),
      do: result(Discogs.add_release_link(scope, id, url), "Linked to Discogs.")

  def handle(
        "edition-add",
        %{"release" => id, "url" => url, "source" => "musicbrainz"},
        scope
      ),
      do: result(MusicBrainz.add_release_link(scope, id, url), "Linked to MusicBrainz.")

  defp result(:ok, message), do: {:info, message}
  defp result({:ok, _}, message), do: {:info, message}
  defp result({:error, :unauthorized}, _), do: {:error, "You can't change this."}
  defp result({:error, message}, _) when is_binary(message), do: {:error, message}
  defp result(_, _), do: {:error, "That didn't work. Try again."}
end
