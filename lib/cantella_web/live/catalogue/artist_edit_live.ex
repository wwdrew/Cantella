defmodule CantellaWeb.Catalogue.ArtistEditLive do
  @moduledoc """
  Renaming an Artist everywhere it's credited (ADR-0009): the new name,
  then a preview of every file it reaches, then approval. Given `?name=`
  (from an artist's menu on the Artists screen), it opens on the preview.
  """
  use CantellaWeb, :live_view

  import CantellaWeb.TaggingComponents, only: [tag_preview: 1]

  alias Cantella.{Catalogue, Repo}
  alias Cantella.Catalogue.Artist
  alias Cantella.Tagging.ArtistEdit

  on_mount {CantellaWeb.UserAuth, {:require, :edit_library}}

  @impl true
  def mount(%{"id" => id} = params, _session, socket) do
    case Catalogue.get_artist(socket.assigns.current_scope, id) do
      {:ok, %{artist: artist}} ->
        socket =
          socket
          |> assign(:page_title, "Rename #{artist.name}")
          |> assign(artist: artist, name: artist.name, plan: nil)

        {:ok, preview_given(socket, params["name"])}

      {:error, _} ->
        {:ok,
         socket
         |> put_flash(:error, "That Artist isn't in the catalogue.")
         |> push_navigate(to: ~p"/artists")}
    end
  end

  defp preview_given(socket, name) when is_binary(name) and name != "" do
    case ArtistEdit.plan(socket.assigns.current_scope, socket.assigns.artist, name) do
      {:ok, plan} -> assign(socket, name: name, plan: plan)
      {:error, :unchanged} -> socket
    end
  end

  defp preview_given(socket, _name), do: socket

  @impl true
  def handle_event("preview", %{"name" => name}, socket) do
    %{current_scope: scope, artist: artist} = socket.assigns

    case ArtistEdit.plan(scope, artist, name) do
      {:ok, plan} ->
        {:noreply, assign(socket, name: name, plan: plan)}

      {:error, :unchanged} ->
        {:noreply, socket |> assign(:name, name) |> put_flash(:error, "Type a new name first.")}
    end
  end

  def handle_event("back", _params, socket), do: {:noreply, assign(socket, :plan, nil)}

  def handle_event("write", _params, socket) do
    %{current_scope: scope, artist: artist, plan: plan} = socket.assigns
    {:ok, _change} = ArtistEdit.create(scope, artist, plan)

    {:noreply,
     socket
     |> put_flash(
       :info,
       "Renaming #{artist.name} to #{plan.name} in #{length(plan.files)} files."
     )
     |> push_navigate(to: ~p"/artists/#{artist.id}")}
  end

  @impl true
  def render(assigns) do
    assigns = assign(assigns, :existing, existing(assigns.name, assigns.artist))

    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
      <.link
        navigate={~p"/artists/#{@artist.id}"}
        class="text-sm text-subtle hover:underline"
      >
        ← {@artist.name}
      </.link>
      <.header>
        Rename {@artist.name}
        <:subtitle>
          Changes the artist and album artist tags that say exactly "{@artist.name}", on every Release
          and Copy. Nothing else is touched.
        </:subtitle>
      </.header>

      <form :if={!@plan} id="artist-editor" phx-submit="preview" class="flex max-w-xl items-end gap-2">
        <div class="fieldset flex-1">
          <label for="artist-name" class="label mb-1">New name</label>
          <input
            type="text"
            id="artist-name"
            name="name"
            value={@name}
            autocomplete="off"
            class="input w-full"
          />
        </div>
        <button id="preview-rename" class="btn btn-primary">Preview changes</button>
      </form>

      <div :if={@plan}>
        <p :if={@existing} id="merge-notice" class="mb-3 text-sm text-info">
          {@existing.name} is already an Artist: this joins the two.
        </p>
        <.tag_preview plan={@plan} />
      </div>
    </Layouts.app>
    """
  end

  defp existing(name, artist) do
    key = Catalogue.key(name)
    key != artist.name_key && Repo.get_by(Artist, name_key: key)
  end
end
