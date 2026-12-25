defmodule CantellaWeb.EventHandlers.MusicBrainz do
  @moduledoc """
  What a page does with the MusicBrainz events its components send: each
  `handle/3` runs one against the context with the Scope, and answers what to
  flash, `{:info | :error, message}`.
  """

  alias Cantella.MusicBrainz

  @doc "Handles the MusicBrainz events these components send, for any page."
  def handle("musicbrainz-unlink", %{"id" => id}, scope),
    do: result(MusicBrainz.unlink(scope, id), "Unlinked from MusicBrainz.")

  def handle("musicbrainz-resolve", %{"id" => id, "choice" => "use"}, scope),
    do: result(MusicBrainz.resolve(scope, id, :use), "Now linked as your tags say.")

  def handle("musicbrainz-resolve", %{"id" => id, "choice" => "keep"}, scope),
    do: result(MusicBrainz.resolve(scope, id, :keep), "Kept the current link.")

  defp result(:ok, message), do: {:info, message}
  defp result({:error, :unauthorized}, _), do: {:error, "You can't change MusicBrainz links."}
  defp result(_, _), do: {:error, "That didn't work. Try again."}
end
