defmodule CantellaWeb.Catalogue.ReleaseRenameLive do
  @moduledoc """
  The old `/releases/:id/rename` address. Renaming happens in place on the
  Release page now (#169), so this sends on anyone with an old link.
  """
  use CantellaWeb, :live_view

  on_mount {CantellaWeb.UserAuth, {:require, :edit_library}}

  @impl true
  def mount(%{"id" => id}, _session, socket),
    do: {:ok, push_navigate(socket, to: ~p"/releases/#{id}?panel=rename")}

  @impl true
  def render(assigns), do: ~H""
end
