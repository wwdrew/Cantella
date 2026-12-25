defmodule CantellaWeb.EventHandlers.Artwork do
  @moduledoc """
  What a page does with the Artwork events its components send: each
  `handle/3` runs one against the context with the Scope, and answers what to
  flash, `{:info | :error, message}`.
  """

  alias Cantella.Artwork

  @doc "Handles the Artwork events these components send, for any page."
  def handle("artwork-keep", %{"id" => id}, scope),
    do: result(Artwork.keep(scope, id), "Kept as it is.")

  def handle("artwork-unkeep", %{"id" => id}, scope),
    do: result(Artwork.unkeep(scope, id), "It'll be checked again.")

  defp result(:ok, message), do: {:info, message}
  defp result({:error, :unauthorized}, _), do: {:error, "You can't change artwork."}
  defp result(_, _), do: {:error, "That didn't work. Try again."}
end
