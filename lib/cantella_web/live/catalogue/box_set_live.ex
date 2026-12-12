defmodule CantellaWeb.Catalogue.BoxSetLive do
  @moduledoc "One box set and the albums in it."
  use CantellaWeb, :live_view

  import CantellaWeb.CatalogueComponents

  alias Cantella.{Authorization, BoxSets, Catalogue}

  on_mount {CantellaWeb.UserAuth, {:require, :view_library}}

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    scope = socket.assigns.current_scope

    case BoxSets.get(scope, id) do
      {:ok, box} ->
        {:ok, %{entries: releases}} =
          Catalogue.list_releases(scope,
            ids: Enum.map(box.releases, & &1.id),
            per_page: 500
          )

        {:ok,
         assign(socket,
           page_title: box.name,
           box: box,
           releases: releases,
           can_edit: Authorization.can?(scope, :edit_library)
         )}

      {:error, _} ->
        {:ok,
         socket
         |> put_flash(:error, "That box set isn't there.")
         |> push_navigate(to: ~p"/box-sets")}
    end
  end

  @impl true
  def handle_event("remove", _params, socket) do
    case BoxSets.remove(socket.assigns.current_scope, socket.assigns.box) do
      :ok ->
        {:noreply,
         socket
         |> put_flash(:info, "No longer a box set. The albums are unchanged.")
         |> push_navigate(to: ~p"/box-sets")}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "That couldn't be done.")}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
      <.header eyebrow="Box set" icon="hero-archive-box">
        {@box.name}
        <:meta>
          {if @box.catalog_number, do: "#{@box.catalog_number} · "}{ngettext(
            "1 album",
            "%{count} albums",
            length(@releases)
          )}
        </:meta>
        <:actions :if={@can_edit}>
          <button
            id="box-remove"
            phx-click="remove"
            data-confirm="Ungroup this box set? The albums and files stay as they are."
            class="btn btn-sm btn-ghost"
          >
            Not a box set
          </button>
        </:actions>
      </.header>
      <p class="mb-4 truncate font-mono text-xs text-faint">{@box.folder}</p>
      <.cover_grid id="box-albums">
        <.release_card :for={release <- @releases} release={release} />
      </.cover_grid>
    </Layouts.app>
    """
  end
end
