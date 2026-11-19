defmodule CantellaWeb.Catalogue.ArtistLive do
  use CantellaWeb, :live_view

  import CantellaWeb.CatalogueComponents
  import CantellaWeb.DiscogsComponents

  alias Cantella.{Authorization, Catalogue, Discogs}
  alias Cantella.Acquisition.{ArtistSetting, Rules, Wanting}

  on_mount {CantellaWeb.UserAuth, {:require, :view_library}}

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    case Catalogue.get_artist(socket.assigns.current_scope, id) do
      {:ok, result} ->
        if connected?(socket) do
          Cantella.Tagging.subscribe_artist(result.artist.id)
          Cantella.Catalogue.Grouping.subscribe()
          Discogs.subscribe()
          Cantella.MusicBrainz.subscribe()
          Cantella.Acquisition.subscribe()
        end

        {:ok,
         socket
         |> assign(:page_title, result.artist.name)
         |> assign(:can_edit, Authorization.can?(socket.assigns.current_scope, :edit_library))
         |> assign(
           :can_search,
           Authorization.can?(socket.assigns.current_scope, :edit_library) and
             Cantella.Acquisition.configured?()
         )
         |> assign(result)
         |> load_discogs()
         |> load_acquisition()}

      {:error, _} ->
        {:ok,
         socket
         |> put_flash(:error, "That Artist isn't in the catalogue.")
         |> push_navigate(to: ~p"/artists")}
    end
  end

  defp load_discogs(socket) do
    id = socket.assigns.artist.id

    assign(socket,
      discogs_configured: Discogs.configured?(),
      discogs_link: Discogs.linked("artist", id),
      discogs_conflict: Discogs.conflict("artist", id),
      discogs_search: Discogs.search_for(id),
      checklist:
        Cantella.Discogs.Checklist.checklist(
          socket.assigns.current_scope,
          id,
          socket.assigns.releases
        )
    )
  end

  # What of this Artist's is Wanted, and their own Download Rules (#121).
  defp load_acquisition(%{assigns: %{can_search: false}} = socket),
    do: assign(socket, wanted: %{}, acquisition: nil)

  defp load_acquisition(socket) do
    id = socket.assigns.artist.id
    {:ok, roots} = Cantella.Library.list_storage_roots(socket.assigns.current_scope)

    assign(socket,
      wanted: Wanting.for_artist(id),
      acquisition: %{
        setting: Wanting.setting(id),
        quality: Rules.list(:quality),
        release: Rules.list(:release),
        metadata: Rules.list(:metadata),
        roots: Enum.filter(roots, &Cantella.Acquisition.Import.writable?/1)
      }
    )
  end

  @impl true
  def handle_event("acq-want", params, socket) do
    attrs = %{
      artist_id: socket.assigns.artist.id,
      source: if(params["type"] == "release-group", do: "musicbrainz", else: "discogs"),
      item_type: params["type"],
      item_id: params["id"],
      title: params["title"],
      year: year(params["year"]),
      edition_type: params["edition_type"],
      edition_id: params["edition_id"],
      edition_title: params["edition_title"]
    }

    {:ok, wanted} = Wanting.want(socket.assigns.current_scope, attrs)

    {:noreply,
     socket |> put_flash(:info, "Wanted: searching for #{wanted.title}.") |> load_acquisition()}
  end

  def handle_event("remove-artist", _params, socket) do
    case Cantella.Acquisition.AddArtist.remove(
           socket.assigns.current_scope,
           socket.assigns.artist
         ) do
      :ok ->
        {:noreply,
         socket
         |> put_flash(:info, "Removed #{socket.assigns.artist.name}.")
         |> push_navigate(to: ~p"/artists")}

      {:error, message} when is_binary(message) ->
        {:noreply, put_flash(socket, :error, message)}
    end
  end

  def handle_event("acq-unwant", %{"wanted" => id}, socket) do
    :ok = Wanting.unwant(socket.assigns.current_scope, id)
    {:noreply, socket |> put_flash(:info, "No longer Wanted.") |> load_acquisition()}
  end

  def handle_event("acq-setting", %{"acquisition" => attrs}, socket) do
    case Wanting.set_artist(socket.assigns.current_scope, socket.assigns.artist.id, attrs) do
      :ok -> {:noreply, socket |> put_flash(:info, "Saved.") |> load_acquisition()}
      _ -> {:noreply, put_flash(socket, :error, "That couldn't be saved.")}
    end
  end

  def handle_event("discogs-" <> _ = event, params, socket) do
    {kind, message} = handle_discogs_event(event, params, socket.assigns.current_scope)
    {:noreply, socket |> put_flash(kind, message) |> load_discogs()}
  end

  @impl true
  def handle_info({:discogs, :changed}, socket), do: {:noreply, load_discogs(socket)}
  def handle_info({:musicbrainz, :changed}, socket), do: {:noreply, load_discogs(socket)}
  def handle_info({:acquisition, :changed}, socket), do: {:noreply, load_acquisition(socket)}

  def handle_info({:release_groups, :changed}, socket) do
    case Catalogue.get_artist(socket.assigns.current_scope, socket.assigns.artist.id) do
      {:ok, result} -> {:noreply, socket |> assign(result) |> load_discogs()}
      {:error, _} -> {:noreply, socket}
    end
  end

  # An Artist edit renames this Artist in place, or merges it into one
  # that already had the new name.
  def handle_info({:tag_change, change}, socket) do
    case Catalogue.get_artist(socket.assigns.current_scope, socket.assigns.artist.id) do
      {:ok, result} ->
        {:noreply,
         socket |> assign(:page_title, result.artist.name) |> assign(result) |> load_discogs()}

      {:error, _} ->
        name = change.details["name"]

        merged =
          name && Cantella.Repo.get_by(Cantella.Catalogue.Artist, name_key: Catalogue.key(name))

        {:noreply,
         push_navigate(socket, to: if(merged, do: ~p"/artists/#{merged.id}", else: ~p"/artists"))}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
      <.header>
        {@artist.name}
        <:subtitle>
          {ngettext("1 Release", "%{count} Releases", length(@releases))}
          <span :if={@appears_on != []}>
            · appears on {ngettext("1 other", "%{count} others", length(@appears_on))}
          </span>
        </:subtitle>
        <:actions :if={@can_edit}>
          <button
            :if={@artist.added_at && @releases == []}
            id="remove-artist"
            phx-click="remove-artist"
            data-confirm={"Remove #{@artist.name}? Nothing of theirs is in the library; what's Wanted of theirs goes too."}
            class="btn btn-sm btn-ghost text-error"
          >
            Remove artist
          </button>
          <.link navigate={~p"/artists/#{@artist.id}/edit"} id="rename-artist" class="btn btn-sm">
            <.icon name="hero-pencil-square" class="size-4" /> Rename…
          </.link>
          <.link
            navigate={~p"/artists/#{@artist.id}/revert"}
            id="revert-artist"
            class="btn btn-sm btn-ghost"
          >
            <.icon name="hero-arrow-uturn-left" class="size-4" /> Revert tags…
          </.link>
          <.link
            :if={@releases != []}
            navigate={~p"/releases/convert?#{[ids: Enum.map_join(@releases, ",", & &1.id)]}"}
            id="convert-artist"
            class="btn btn-sm btn-ghost"
          >
            <.icon name="hero-arrow-path-rounded-square" class="size-4" /> Convert…
          </.link>
        </:actions>
      </.header>

      <.discogs_conflict
        :if={@discogs_conflict}
        conflict={@discogs_conflict}
        current={@discogs_link}
        can_edit={@can_edit}
      />
      <.discogs_link :if={@discogs_link} link={@discogs_link} can_edit={@can_edit} />
      <.candidate_picker
        :if={
          !@discogs_link and @can_edit and @discogs_configured and
            (@discogs_search != nil or @releases != [])
        }
        id="discogs-candidates"
        artist={@artist}
        release_count={length(@releases)}
        search={@discogs_search}
      />

      <.artist_acquisition :if={@acquisition} acquisition={@acquisition} />

      <.discography
        :if={@checklist}
        checklist={@checklist}
        artist={@artist}
        can_edit={@can_edit}
        can_search={@can_search}
        wanted={@wanted}
      />

      <.cover_grid :if={!@checklist and @releases != []} id="artist-releases">
        <.release_group_card
          :for={entry <- Catalogue.by_release_group(@releases)}
          entry={entry}
          show_artist={false}
        />
      </.cover_grid>

      <section :if={@appears_on != []} class="space-y-3 pt-4">
        <h2 class="font-semibold">Appears on</h2>
        <.cover_grid id="appears-on">
          <.release_card :for={release <- @appears_on} release={release} />
        </.cover_grid>
      </section>
    </Layouts.app>
    """
  end

  defp year(text) do
    case Integer.parse(to_string(text)) do
      {year, ""} -> year
      _ -> nil
    end
  end

  attr :acquisition, :map, required: true

  defp artist_acquisition(assigns) do
    ~H"""
    <.form
      for={%{}}
      as={:acquisition}
      id="artist-acquisition"
      phx-change="acq-setting"
      class="mb-6 flex flex-wrap items-center gap-x-4 gap-y-2 rounded-box border border-base-300 px-4 py-3 text-sm"
    >
      <label class="flex items-center gap-2">
        Wanted
        <select
          name="acquisition[wanted_mode]"
          id="acquisition-wanted-mode"
          class="select select-xs w-auto"
        >
          {Phoenix.HTML.Form.options_for_select(
            [
              {"Only what you choose", "none"},
              {"Every missing album", "all"},
              {"New releases from now on", "future"},
              {"The latest album", "latest"}
            ],
            @acquisition.setting.wanted_mode
          )}
        </select>
      </label>
      <label
        :for={
          {field, label, profiles} <- [
            {:quality_profile_id, "Quality", @acquisition.quality},
            {:release_profile_id, "Release", @acquisition.release},
            {:metadata_profile_id, "Kinds", @acquisition.metadata}
          ]
        }
        class="flex items-center gap-2"
      >
        {label}
        <select
          name={"acquisition[#{field}]"}
          id={"acquisition-#{field}"}
          class="select select-xs w-auto"
        >
          {Phoenix.HTML.Form.options_for_select(
            [{"The library's", ""} | Enum.map(profiles, &{&1.name, &1.id})],
            Map.get(@acquisition.setting, field) || ""
          )}
        </select>
      </label>
      <label :for={kind <- ~w(lossless lossy)} class="flex items-center gap-2">
        {String.capitalize(kind)} into
        <select
          name={"acquisition[#{kind}_root_id]"}
          id={"acquisition-#{kind}-root"}
          class="select select-xs w-auto"
        >
          {Phoenix.HTML.Form.options_for_select(
            [
              {"The library's", ""}
              | for(
                  root <- @acquisition.roots,
                  Cantella.Acquisition.Import.holds?(root, kind),
                  do: {root.name, root.id}
                )
            ],
            Map.get(@acquisition.setting, :"#{kind}_root_id") || ""
          )}
        </select>
      </label>
      <span :if={@acquisition.setting.wanted_mode != "none"} class="text-xs text-muted">
        {mode_note(@acquisition.setting)}
      </span>
    </.form>
    """
  end

  defp mode_note(%ArtistSetting{wanted_mode: "all"}),
    do: "Missing albums of the kinds counted are Wanted, now and as they're listed."

  defp mode_note(%ArtistSetting{wanted_mode: "future"}),
    do: "Albums listed from now on are Wanted."

  defp mode_note(%ArtistSetting{wanted_mode: "latest"}),
    do: "The latest album is Wanted while it's missing."
end
