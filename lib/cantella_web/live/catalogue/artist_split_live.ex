defmodule CantellaWeb.Catalogue.ArtistSplitLive do
  @moduledoc """
  Split artist (#177): an Editor names the artists a credit such as
  "Korn & The Dust Brothers" is made of, filled in with the parts its name
  joins. The credit keeps its name on its tracks; each artist lists them
  as tracks they appear on. Nothing is written to files.
  """
  use CantellaWeb, :live_view

  import CantellaWeb.CatalogueComponents

  alias Cantella.Catalogue
  alias Cantella.Catalogue.{Artist, Collaborations}

  on_mount {CantellaWeb.UserAuth, {:require, :edit_library}}

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    case Catalogue.get_artist(socket.assigns.current_scope, id) do
      {:ok, %{artist: %Artist{} = artist}} ->
        split = Collaborations.split_of(artist.id)

        names =
          cond do
            split && split.status == :split -> Enum.map(split.split_members, & &1.member.name)
            split && split.parts != [] -> split.parts
            parts = Collaborations.parts(artist.name) -> parts
            true -> [artist.name, ""]
          end

        {:ok, assign(socket, page_title: "Split #{artist.name}", artist: artist, names: names)}

      _ ->
        {:ok,
         socket
         |> put_flash(:error, "That Artist isn't in the catalogue.")
         |> push_navigate(to: ~p"/artists")}
    end
  end

  @impl true
  def handle_event("change", %{"names" => names}, socket),
    do: {:noreply, assign(socket, :names, ordered(names))}

  def handle_event("add", _params, socket),
    do: {:noreply, assign(socket, :names, socket.assigns.names ++ [""])}

  def handle_event("remove", %{"i" => i}, socket) do
    names = socket.assigns.names

    case CantellaWeb.Params.int(i) do
      nil -> {:noreply, socket}
      i -> {:noreply, assign(socket, :names, List.delete_at(names, i))}
    end
  end

  def handle_event("split", %{"names" => names}, socket) do
    case Collaborations.split(
           socket.assigns.current_scope,
           socket.assigns.artist.id,
           ordered(names)
         ) do
      :ok ->
        {:noreply,
         socket
         |> put_flash(:info, "#{socket.assigns.artist.name} is split into its artists.")
         |> push_navigate(to: ~p"/artists/#{socket.assigns.artist.id}")}

      {:error, :too_few} ->
        {:noreply, put_flash(socket, :error, "Name at least two artists.")}
    end
  end

  # The form's names arrive keyed by position.
  defp ordered(names) when is_map(names),
    do:
      names |> Enum.sort_by(fn {i, _} -> CantellaWeb.Params.int(i) end) |> Enum.map(&elem(&1, 1))

  defp ordered(names), do: names

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
      <.header eyebrow="Artist" icon="hero-scissors">
        Split {@artist.name}
        <:subtitle>
          Name each artist in this credit. Its tracks keep the credit as it's written; each
          artist lists them as tracks they appear on.
        </:subtitle>
        <:actions>
          <.link navigate={~p"/artists/#{@artist.id}"} class="btn btn-ghost btn-sm">Cancel</.link>
        </:actions>
      </.header>

      <form id="split-form" phx-change="change" phx-submit="split" class="panel max-w-xl space-y-3">
        <div :for={{name, i} <- Enum.with_index(@names)} class="flex items-center gap-3">
          <.artist_portrait name={if name == "", do: "?", else: name} class="size-10" text="text-sm" />
          <input
            type="text"
            name={"names[#{i}]"}
            id={"split-name-#{i}"}
            value={name}
            placeholder="Artist name"
            class="input input-sm flex-1"
            autocomplete="off"
          />
          <button
            :if={length(@names) > 2}
            type="button"
            phx-click="remove"
            phx-value-i={i}
            class="btn btn-ghost btn-sm btn-square"
            aria-label="Remove"
          >
            <.icon name="hero-x-mark" class="size-4" />
          </button>
        </div>
        <div class="flex items-center gap-2 pt-2">
          <button type="button" id="split-add" phx-click="add" class="btn btn-ghost btn-sm">
            <.icon name="hero-plus" class="size-4" /> Another artist
          </button>
          <button id="split-save" class="btn btn-primary btn-sm ml-auto">Split</button>
        </div>
      </form>
    </Layouts.app>
    """
  end
end
