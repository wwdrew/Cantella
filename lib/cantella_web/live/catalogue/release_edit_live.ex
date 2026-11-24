defmodule CantellaWeb.Catalogue.ReleaseEditLive do
  @moduledoc """
  The old `/releases/:id/edit` address. Editing happens in place on the
  Release page now (#169), so this sends on anyone with an old link or
  bookmark, keeping `use` and `put_back`.
  """
  use CantellaWeb, :live_view

  on_mount {CantellaWeb.UserAuth, {:require, :edit_library}}

  @impl true
  def mount(%{"id" => id} = params, _session, socket) do
    query = [panel: "edit"] ++ for(k <- ~w(use put_back track), params[k], do: {k, params[k]})
    {:ok, push_navigate(socket, to: ~p"/releases/#{id}?#{query}")}
  end

  @impl true
  def render(assigns), do: ~H""
end
