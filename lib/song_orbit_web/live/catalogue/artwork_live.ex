defmodule SongOrbitWeb.Catalogue.ArtworkLive do
  @moduledoc """
  The Artwork finder's list (#64): every Release whose art has a problem
  or a warning, problems first, narrowed by rule.
  """
  use SongOrbitWeb, :live_view

  import SongOrbitWeb.ArtworkComponents

  alias SongOrbit.{Artwork, Authorization}

  on_mount {SongOrbitWeb.UserAuth, {:require, :edit_library}}

  @rules Artwork.problems() ++ ["small", "kept"]

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Artwork.subscribe()
    {:ok, assign(socket, page_title: "Artwork", rule: nil)}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    rule = if params["rule"] in @rules, do: params["rule"]
    {:noreply, socket |> assign(:rule, rule) |> load()}
  end

  defp load(socket) do
    assign(socket,
      rows: Artwork.list(socket.assigns.rule),
      counts: Artwork.counts(),
      min_size: Artwork.min_size()
    )
  end

  @impl true
  def handle_event("artwork-" <> _ = event, params, socket) do
    {kind, message} = handle_artwork_event(event, params, socket.assigns.current_scope)
    {:noreply, socket |> put_flash(kind, message) |> load()}
  end

  def handle_event("min-size", %{"min_size" => size}, socket) do
    case Artwork.set_min_size(socket.assigns.current_scope, size) do
      :ok -> {:noreply, socket |> put_flash(:info, "Small is now under #{size}px.") |> load()}
      _ -> {:noreply, put_flash(socket, :error, "Give a size between 100 and 10000 pixels.")}
    end
  end

  @impl true
  def handle_info({:artwork, :changed}, socket), do: {:noreply, load(socket)}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket}>
      <.header>
        Artwork
        <:subtitle>
          Releases whose front cover is missing, in only one place, or disagrees with itself.
          Nothing is changed here.
        </:subtitle>
      </.header>

      <nav id="artwork-rules" class="flex flex-wrap gap-2 text-sm" aria-label="Rules">
        <.link
          patch={~p"/releases/artwork"}
          class={["btn btn-xs", if(@rule == nil, do: "btn-primary", else: "btn-ghost")]}
        >
          Everything
        </.link>
        <.link
          :for={rule <- rules()}
          :if={@counts[rule] > 0 or @rule == rule}
          id={"artwork-rule-#{rule}"}
          patch={~p"/releases/artwork?rule=#{rule}"}
          class={["btn btn-xs", if(@rule == rule, do: "btn-primary", else: "btn-ghost")]}
        >
          {label(rule)} <span class="tabular-nums opacity-70">{@counts[rule]}</span>
        </.link>
      </nav>

      <form
        :if={Authorization.can?(@current_scope, :manage_settings)}
        id="artwork-min-size"
        phx-submit="min-size"
        class="flex items-center gap-2 text-sm"
      >
        <label for="artwork-min-size-input" class="text-base-content/70">
          Small means under
        </label>
        <input
          id="artwork-min-size-input"
          type="number"
          name="min_size"
          value={@min_size}
          min="100"
          max="10000"
          class="input input-xs w-24"
        /> px on the short side <button class="btn btn-xs">Save</button>
      </form>

      <p :if={@rows == []} id="artwork-empty" class="text-sm text-base-content/60">
        {if @rule, do: "Nothing here.", else: "Every Release's art looks right."}
        <.link navigate={~p"/releases"} class="link">Back to Releases</.link>
      </p>

      <div id="artwork-list" class="space-y-3">
        <.artwork_status
          :for={row <- @rows}
          id={"artwork-#{row.release.id}"}
          row={row}
          can_edit
        />
      </div>
    </Layouts.app>
    """
  end

  defp rules, do: @rules
end
