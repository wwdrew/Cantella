defmodule CantellaWeb.Catalogue.ArtworkLive do
  @moduledoc """
  The Artwork finder's list (#64): every Release whose art has a problem
  or a warning, problems first, narrowed by rule.
  """
  use CantellaWeb, :live_view

  import CantellaWeb.MetadataComponents

  import CantellaWeb.ArtworkComponents
  import CantellaWeb.WorklistComponents

  alias Cantella.{Artwork, Authorization}

  on_mount {CantellaWeb.UserAuth, {:require, :edit_library}}

  @rules Artwork.problems() ++ ["small", "different_from_edition", "kept"]

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Artwork.subscribe()

    {:ok,
     socket
     |> init()
     |> update(:folded, &MapSet.put(&1, "artwork-settings"))
     |> assign(page_title: "Artwork", rule: nil, selected: MapSet.new())}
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
      min_size: Artwork.min_size(),
      embed_sizes: Artwork.embed_sizes(),
      image_types: Artwork.image_types()
    )
  end

  @impl true
  def handle_event("artwork-select", %{"id" => id}, socket) do
    selected = socket.assigns.selected

    selected =
      if MapSet.member?(selected, id),
        do: MapSet.delete(selected, id),
        else: MapSet.put(selected, id)

    {:noreply, assign(socket, :selected, selected)}
  end

  def handle_event("artwork-select-all", _params, socket) do
    ids = for row <- socket.assigns.rows, one_answer?(row), not row.kept, do: row.release.id
    {:noreply, assign(socket, :selected, MapSet.new(ids))}
  end

  def handle_event("artwork-" <> _ = event, params, socket) do
    {kind, message} = EventHandlers.Artwork.handle(event, params, socket.assigns.current_scope)
    {:noreply, socket |> put_flash(kind, message) |> load()}
  end

  def handle_event("min-size", %{"min_size" => size}, socket) do
    case Artwork.set_min_size(socket.assigns.current_scope, size) do
      :ok -> {:noreply, socket |> put_flash(:info, "Small is now under #{size}px.") |> load()}
      _ -> {:noreply, put_flash(socket, :error, "Give a size between 100 and 10000 pixels.")}
    end
  end

  def handle_event("embed-sizes", %{"sizes" => sizes}, socket) do
    case Artwork.set_embed_sizes(socket.assigns.current_scope, sizes) do
      :ok -> {:noreply, socket |> put_flash(:info, "Embedded cover sizes saved.") |> load()}
      _ -> {:noreply, put_flash(socket, :error, "Give sizes between 100 and 10000 pixels.")}
    end
  end

  def handle_event("image-types", params, socket) do
    types = Map.get(params, "types", [])

    case Artwork.set_image_types(socket.assigns.current_scope, types) do
      :ok -> {:noreply, socket |> put_flash(:info, "Image types saved.") |> load()}
      _ -> {:noreply, put_flash(socket, :error, "That couldn't be saved.")}
    end
  end

  @impl true
  def handle_info({:artwork, :changed}, socket), do: {:noreply, load(socket)}

  @impl true
  def render(assigns) do
    assigns = assign(assigns, :artists, by_artist(assigns.rows))

    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
      <.metadata_tabs current={:artwork} />
      <.header eyebrow="Manage" icon="hero-tag">Artwork</.header>

      <.help_panel
        id="artwork-help"
        steps={[
          "Click an artist to open it.",
          "Each release shows what's wrong with its cover, such as no cover, a cover that's too small, or covers that don't agree.",
          "Press \"Use the edition's cover…\" or \"Fix…\" to choose a better one. You'll see a preview before anything changes.",
          "Happy with a cover as it is? Press \"Keep as it is\" and it stops being listed."
        ]}
      >
        Cover art makes your library easy to browse and shows up in your music player. Cantella
        checks every album's cover and lists the ones that are missing, too small, or inconsistent
        between your files.
      </.help_panel>

      <nav
        id="artwork-rules"
        class="flex flex-wrap items-center gap-2 pb-2 text-sm"
        aria-label="Rules"
      >
        <span class="text-muted">Show only:</span>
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

      <div :if={Authorization.can?(@current_scope, :manage_settings)} class="mb-3">
        <.item_fold id="artwork-settings" key="artwork-settings" folded={@folded}>
          <:header>
            <span class="font-medium">Settings: what counts as small, and which images to save</span>
          </:header>
          <div class="space-y-3">
            <form id="artwork-min-size" phx-submit="min-size" class="flex items-center gap-2 text-sm">
              <label for="artwork-min-size-input" class="text-subtle">
                A cover is "small" if it's under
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

            <form
              id="artwork-embed-sizes"
              phx-submit="embed-sizes"
              class="flex flex-wrap items-center gap-2 text-sm"
            >
              <span class="text-subtle">Covers saved inside files are at most</span>
              <label :for={{codec, label} <- codecs()} class="flex items-center gap-1">
                <input
                  type="number"
                  name={"sizes[#{codec}]"}
                  value={@embed_sizes[codec]}
                  min="100"
                  max="10000"
                  class="input input-xs w-20"
                />
                <span class="text-subtle">{label}</span>
              </label>
              <span class="text-subtle">px</span>
              <button class="btn btn-xs">Save</button>
            </form>

            <form
              id="artwork-image-types"
              phx-submit="image-types"
              class="flex flex-wrap items-center gap-3 text-sm"
            >
              <span class="text-subtle">Images kept in the album folder:</span>
              <label :for={type <- Artwork.image_types_offered()} class="flex items-center gap-1">
                <input
                  type="checkbox"
                  name="types[]"
                  value={type}
                  checked={type in @image_types}
                  disabled={type == "Front"}
                  class="checkbox checkbox-xs"
                />
                {type}
              </label>
              <button class="btn btn-xs">Save</button>
            </form>
          </div>
        </.item_fold>
      </div>

      <.empty :if={@rows == []} id="artwork-empty">
        {if @rule, do: "Nothing here.", else: "All done: every release's cover looks right."}
        <.link navigate={~p"/releases"} class="link">Back to Releases</.link>
      </.empty>

      <div
        :if={Enum.any?(@rows, &(one_answer?(&1) and not &1.kept))}
        class="mb-2 flex items-center gap-2"
      >
        <button id="artwork-select-all" phx-click="artwork-select-all" class="btn btn-xs btn-ghost">
          Tick every release that has one obvious fix
        </button>
        <.link
          :if={MapSet.size(@selected) > 0}
          id="artwork-fix-selected"
          navigate={~p"/releases/artwork/fix?ids=#{Enum.join(@selected, ",")}"}
          class="btn btn-xs btn-primary"
        >
          Preview {ngettext("1 fix", "%{count} fixes", MapSet.size(@selected))}
        </.link>
      </div>

      <div id="artwork-list" class="space-y-2">
        <.artist_fold
          :for={artist <- @artists}
          id={"artwork-artist-#{artist.key}"}
          group={artist}
          open={@open}
        >
          <:summary :let={group}>
            {ngettext("1 release to look at", "%{count} releases to look at", length(group.rows))}
          </:summary>
          <.item_fold
            :for={row <- artist.rows}
            id={"artwork-item-#{row.release.id}"}
            key={row.release.id}
            folded={@folded}
          >
            <:header>
              <span class="font-medium">{row.release.title}</span>
              <span class="text-xs text-muted">
                {CantellaWeb.CatalogueComponents.edition_line(row.release)}
              </span>
              <span class="ml-auto text-xs text-warning">
                {Enum.map_join(row.problems ++ row.warnings, ", ", &label/1)}
              </span>
            </:header>
            <.artwork_status
              id={"artwork-#{row.release.id}"}
              row={row}
              selected={!row.kept && MapSet.member?(@selected, row.release.id)}
              can_edit
              heading={false}
            />
          </.item_fold>
        </.artist_fold>
      </div>
    </Layouts.app>
    """
  end

  defp rules, do: @rules

  defp codecs,
    do: [
      {"flac", "FLAC"},
      {"alac", "ALAC"},
      {"mp3", "MP3"},
      {"aac", "AAC"},
      {"vorbis", "Vorbis"},
      {"opus", "Opus"}
    ]
end
