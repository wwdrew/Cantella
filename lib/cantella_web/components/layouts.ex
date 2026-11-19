defmodule CantellaWeb.Layouts do
  @moduledoc """
  This module holds layouts and related functionality
  used by your application.
  """
  use CantellaWeb, :html

  # Embed all files in layouts/* within this module.
  # The default root.html.heex file contains the HTML
  # skeleton of your application, namely HTML headers
  # and other static content.
  embed_templates "layouts/*"

  @doc """
  Renders your app layout.

  This function is typically invoked from every template,
  and it often contains your application menu, sidebar,
  or similar.

  ## Examples

      <Layouts.app flash={@flash}>
        <h1>Content</h1>
      </Layouts.app>

  """
  attr :flash, :map, required: true, doc: "the map of flash messages"

  attr :current_scope, :map,
    default: nil,
    doc: "the current [scope](https://hexdocs.pm/phoenix/scopes.html)"

  attr :socket, :any,
    default: nil,
    doc: "the LiveView socket; when given, the Activity drawer is shown"

  slot :inner_block, required: true

  def app(assigns) do
    assigns = assign(assigns, :view, assigns.socket && assigns.socket.view)

    ~H"""
    <div class="drawer lg:drawer-open">
      <input id="nav-drawer" type="checkbox" class="drawer-toggle" />

      <div class="drawer-content flex min-h-screen flex-col">
        <header class="sticky top-0 z-30 flex items-center gap-3 border-b border-base-300 bg-base-200/90 px-4 py-2 backdrop-blur sm:px-6">
          <label
            for="nav-drawer"
            class="btn btn-ghost btn-sm btn-square lg:hidden"
            aria-label="Open navigation"
          >
            <.icon name="hero-bars-3" class="size-5" />
          </label>
          <span class="font-semibold tracking-tight lg:hidden">Cantella</span>

          <form
            :if={@current_scope && @view != CantellaWeb.Catalogue.SearchLive}
            id="top-search"
            action={~p"/search"}
            method="get"
            class="hidden max-w-sm flex-1 sm:block"
          >
            <label class="input input-sm w-full bg-base-100">
              <.icon name="hero-magnifying-glass" class="size-4 opacity-60" />
              <input type="search" name="q" placeholder="Search the library" class="grow" />
            </label>
          </form>

          <div class="ml-auto flex items-center gap-3 text-sm">
            <.link
              :if={@current_scope}
              navigate={~p"/search"}
              class="btn btn-ghost btn-sm btn-square sm:hidden"
              aria-label="Search"
            >
              <.icon name="hero-magnifying-glass" class="size-5" />
            </.link>
            <.theme_toggle />
            <div :if={@current_scope} class="dropdown dropdown-end">
              <div
                id="current-user"
                tabindex="0"
                role="button"
                class="flex items-center gap-2 rounded-full py-1 pr-3 pl-1 hover:bg-base-300"
              >
                <span class="grid size-7 place-items-center rounded-full bg-base-300 text-xs font-semibold uppercase">
                  {String.first(@current_scope.user.username)}
                </span>
                <span class="hidden sm:inline">{@current_scope.user.username}</span>
              </div>
              <ul
                tabindex="0"
                class="dropdown-content menu z-40 mt-2 w-48 rounded-box border border-base-300 bg-base-200 p-2 shadow-lg"
              >
                <li class="menu-title">
                  {@current_scope.user.username} · {@current_scope.user.role}
                </li>
                <li>
                  <.link id="log-out" href={~p"/logout"} method="delete">
                    <.icon name="hero-arrow-right-start-on-rectangle" class="size-4" /> Log out
                  </.link>
                </li>
              </ul>
            </div>
          </div>
        </header>

        <main class={["flex-1 px-4 py-6 sm:px-6 lg:px-8", @socket && "pb-24"]}>
          <div class="mx-auto max-w-6xl space-y-4">
            {render_slot(@inner_block)}
          </div>
        </main>
      </div>

      <div class="drawer-side z-50">
        <label for="nav-drawer" class="drawer-overlay" aria-label="Close navigation"></label>
        <.sidebar current_scope={@current_scope} view={@view} socket={@socket} />
      </div>
    </div>

    {@socket && @current_scope &&
      live_render(@socket, CantellaWeb.ActivityLive, id: "activity", sticky: true)}

    <.flash_group flash={@flash} />
    """
  end

  attr :current_scope, :map, required: true
  attr :view, :atom, required: true
  attr :socket, :any, required: true

  # Spec §10. Sections that aren't built yet are shown, disabled, so the
  # shape of the app is visible from the start.
  defp sidebar(assigns) do
    ~H"""
    <aside
      id="sidebar"
      class="flex min-h-full w-64 flex-col gap-6 border-r border-base-300 bg-base-200 px-3 py-4"
    >
      <.link navigate={~p"/"} class="flex items-center gap-3 px-2">
        <span class="grid size-10 place-items-center rounded-xl bg-base-300">
          <.icon name="hero-musical-note" class="size-5 text-primary" />
        </span>
        <span>
          <span class="block font-semibold leading-tight tracking-tight">Cantella</span>
          <span class="block text-xs text-base-content/60">Music management</span>
        </span>
      </.link>

      <nav :if={@current_scope} class="flex flex-1 flex-col gap-6 text-sm">
        <.nav_section title="Workspace">
          <.nav_item
            id="nav-overview"
            icon="hero-squares-2x2"
            navigate={~p"/"}
            active={@view == CantellaWeb.OverviewLive}
          >
            Overview
          </.nav_item>
          <.nav_item
            :if={can?(@current_scope, :view_library)}
            id="nav-files"
            icon="hero-musical-note"
            navigate={~p"/library/files"}
            active={@view in [CantellaWeb.Library.AudioFilesLive, CantellaWeb.Library.AudioFileLive]}
          >
            Library
          </.nav_item>
          <.nav_item
            :if={can?(@current_scope, :view_library)}
            id="nav-artists"
            icon="hero-user-group"
            navigate={~p"/artists"}
            active={@view in [CantellaWeb.Catalogue.ArtistsLive, CantellaWeb.Catalogue.ArtistLive]}
          >
            Artists
          </.nav_item>
          <.nav_item
            :if={can?(@current_scope, :view_library)}
            id="nav-releases"
            icon="hero-rectangle-stack"
            navigate={~p"/releases"}
            active={@view in [CantellaWeb.Catalogue.ReleasesLive, CantellaWeb.Catalogue.ReleaseLive]}
          >
            Releases
          </.nav_item>
          <.nav_item
            :if={can?(@current_scope, :view_library)}
            id="nav-your-discogs"
            icon="hero-circle-stack"
            navigate={~p"/your-discogs"}
            active={@view == CantellaWeb.Catalogue.YourDiscogsLive}
          >
            Your Discogs
          </.nav_item>
          <.nav_item
            :if={can?(@current_scope, :view_library)}
            id="nav-discover"
            icon="hero-sparkles"
            navigate={~p"/discover"}
            active={@view == CantellaWeb.DiscoverLive}
          >
            Discover
            <:badge :if={@socket}>
              {live_render(@socket, CantellaWeb.DiscoverCountLive,
                id: "discover-count-live",
                sticky: true,
                container: {:span, class: "ml-auto"}
              )}
            </:badge>
          </.nav_item>
        </.nav_section>

        <.nav_section title="Management">
          <.nav_item
            :if={can?(@current_scope, :view_library)}
            id="nav-wanted"
            icon="hero-star"
            navigate={~p"/wanted"}
            active={@view in [CantellaWeb.WantedLive, CantellaWeb.AddArtistLive]}
          >
            Wanted
          </.nav_item>
          <.nav_item
            :if={can?(@current_scope, :view_library)}
            id="nav-downloads"
            icon="hero-arrow-down-tray"
            navigate={~p"/downloads"}
            active={
              @view in [
                CantellaWeb.Downloads.DownloadsLive,
                CantellaWeb.Downloads.SearchLive,
                CantellaWeb.Downloads.DownloadLive
              ]
            }
          >
            Downloads
          </.nav_item>
          <.nav_item
            :if={can?(@current_scope, :view_library)}
            id="nav-metadata"
            icon="hero-tag"
            navigate={~p"/metadata"}
            active={@view == CantellaWeb.MetadataLive}
          >
            Metadata
          </.nav_item>
          <.nav_item
            :if={can?(@current_scope, :view_library)}
            id="nav-organisation"
            icon="hero-folder"
            navigate={~p"/organisation"}
            active={@view == CantellaWeb.OrganisationLive}
          >
            Organisation
          </.nav_item>
          <.nav_item
            :if={can?(@current_scope, :view_library)}
            id="nav-recycle-bin"
            icon="hero-trash"
            navigate={~p"/recycle-bin"}
            active={@view == CantellaWeb.RecycleBinLive}
          >
            Recycle Bin
          </.nav_item>
          <.nav_item
            :if={can?(@current_scope, :view_library)}
            id="nav-tag-history"
            icon="hero-clock"
            navigate={~p"/tags/history"}
            active={@view in [CantellaWeb.Tagging.TagHistoryLive, CantellaWeb.Tagging.TagChangeLive]}
          >
            Tag History
          </.nav_item>
          <.nav_item
            :if={can?(@current_scope, :view_library)}
            id="nav-activity"
            icon="hero-queue-list"
            navigate={~p"/activity"}
            active={@view == CantellaWeb.ActivityJobsLive}
          >
            Activity & Jobs
          </.nav_item>
        </.nav_section>

        <.nav_section title="Configuration" class="mt-auto">
          <.nav_item
            id="nav-your-settings"
            icon="hero-user-circle"
            navigate={~p"/settings/you"}
            active={@view == CantellaWeb.Settings.YourSettingsLive}
          >
            Your settings
          </.nav_item>
          <.nav_item
            :if={can?(@current_scope, :manage_settings)}
            id="nav-integrations"
            icon="hero-puzzle-piece"
            navigate={~p"/settings/integrations"}
            active={@view == CantellaWeb.Settings.IntegrationsLive}
          >
            Integrations
          </.nav_item>
          <.nav_item
            :if={can?(@current_scope, :manage_settings)}
            id="nav-conversion"
            icon="hero-arrow-path-rounded-square"
            navigate={~p"/settings/conversion"}
            active={@view == CantellaWeb.Settings.ConversionLive}
          >
            Conversion
          </.nav_item>
          <.nav_item
            :if={can?(@current_scope, :manage_settings)}
            id="nav-rips"
            icon="hero-check-badge"
            navigate={~p"/settings/rips"}
            active={@view == CantellaWeb.Settings.RipsLive}
          >
            Rip verification
          </.nav_item>
          <.nav_item
            :if={can?(@current_scope, :manage_settings)}
            id="nav-replaygain"
            icon="hero-speaker-wave"
            navigate={~p"/settings/replaygain"}
            active={@view == CantellaWeb.Settings.ReplayGainLive}
          >
            ReplayGain
          </.nav_item>
          <.nav_item
            :if={can?(@current_scope, :manage_settings)}
            id="nav-acquisition"
            icon="hero-cloud-arrow-down"
            navigate={~p"/settings/acquisition"}
            active={@view == CantellaWeb.Settings.AcquisitionLive}
          >
            Acquisition
          </.nav_item>
          <.nav_item
            :if={can?(@current_scope, :manage_settings)}
            id="nav-download-rules"
            icon="hero-adjustments-horizontal"
            navigate={~p"/settings/download-rules"}
            active={@view == CantellaWeb.Settings.DownloadRulesLive}
          >
            Download Rules
          </.nav_item>
          <.nav_item
            :if={can?(@current_scope, :manage_storage_roots)}
            id="nav-storage-roots"
            icon="hero-server-stack"
            navigate={~p"/settings/storage-roots"}
            active={@view == CantellaWeb.Settings.StorageRootsLive}
          >
            Storage Roots
          </.nav_item>
          <.nav_item
            :if={can?(@current_scope, :manage_users)}
            id="nav-users"
            icon="hero-users"
            navigate={~p"/admin/users"}
            active={@view == CantellaWeb.Admin.UsersLive}
          >
            Users
          </.nav_item>
        </.nav_section>
      </nav>
    </aside>
    """
  end

  attr :title, :string, required: true
  attr :class, :string, default: nil
  slot :inner_block, required: true

  defp nav_section(assigns) do
    ~H"""
    <div class={@class}>
      <p class="px-2 pb-1 text-xs font-medium uppercase tracking-wider text-base-content/50">
        {@title}
      </p>
      <ul class="space-y-0.5">{render_slot(@inner_block)}</ul>
    </div>
    """
  end

  attr :id, :string, default: nil
  attr :icon, :string, required: true
  attr :navigate, :string, default: nil, doc: "omit for a section that isn't built yet"
  attr :active, :boolean, default: false
  slot :inner_block, required: true
  slot :badge, doc: "shown at the item's end"

  defp nav_item(%{navigate: nil} = assigns) do
    ~H"""
    <li>
      <span
        class="flex cursor-default items-center gap-3 rounded-lg px-2 py-1.5 text-base-content/35"
        title="Coming later"
        aria-disabled="true"
      >
        <.icon name={@icon} class="size-5" /> {render_slot(@inner_block)}
      </span>
    </li>
    """
  end

  defp nav_item(assigns) do
    ~H"""
    <li>
      <.link
        id={@id}
        navigate={@navigate}
        aria-current={@active && "page"}
        class={[
          "flex items-center gap-3 rounded-lg px-2 py-1.5",
          if(@active,
            do: "bg-base-300 font-medium",
            else: "text-base-content/75 hover:bg-base-300/60"
          )
        ]}
      >
        <.icon name={@icon} class="size-5" /> {render_slot(@inner_block)} {render_slot(@badge)}
      </.link>
    </li>
    """
  end

  defp can?(scope, action), do: Cantella.Authorization.can?(scope, action)

  @doc "Centred single-card layout for pages shown before login (login, first-run setup)."
  attr :flash, :map, required: true
  attr :title, :string, required: true
  attr :subtitle, :string, default: nil
  slot :inner_block, required: true

  def auth(assigns) do
    ~H"""
    <main class="flex min-h-screen items-center justify-center bg-base-200 px-4">
      <div class="w-full max-w-sm rounded-lg border border-base-300 bg-base-100 p-6 shadow-sm">
        <div class="mb-6 flex items-center gap-2 font-semibold tracking-tight">
          <.icon name="hero-musical-note" class="size-5 text-primary" /> Cantella
        </div>
        <h1 class="text-lg font-semibold">{@title}</h1>
        <p :if={@subtitle} class="mt-1 text-sm text-base-content/70">{@subtitle}</p>
        <div class="mt-6">{render_slot(@inner_block)}</div>
      </div>
    </main>

    <.flash_group flash={@flash} />
    """
  end

  @doc """
  Shows the flash group with standard titles and content.

  ## Examples

      <.flash_group flash={@flash} />
  """
  attr :flash, :map, required: true, doc: "the map of flash messages"
  attr :id, :string, default: "flash-group", doc: "the optional id of flash container"

  def flash_group(assigns) do
    ~H"""
    <div id={@id} aria-live="polite">
      <.flash kind={:info} flash={@flash} />
      <.flash kind={:error} flash={@flash} />

      <.flash
        id="client-error"
        kind={:error}
        title={gettext("We can't find the internet")}
        phx-disconnected={show(".phx-client-error #client-error") |> JS.remove_attribute("hidden")}
        phx-connected={hide("#client-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        {gettext("Attempting to reconnect")}
        <.icon name="hero-arrow-path" class="ml-1 size-3 motion-safe:animate-spin" />
      </.flash>

      <.flash
        id="server-error"
        kind={:error}
        title={gettext("Something went wrong!")}
        phx-disconnected={show(".phx-server-error #server-error") |> JS.remove_attribute("hidden")}
        phx-connected={hide("#server-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        {gettext("Attempting to reconnect")}
        <.icon name="hero-arrow-path" class="ml-1 size-3 motion-safe:animate-spin" />
      </.flash>
    </div>
    """
  end

  @doc """
  Provides dark vs light theme toggle based on themes defined in app.css.

  See <head> in root.html.heex which applies the theme before page load.
  """
  def theme_toggle(assigns) do
    ~H"""
    <div class="card relative flex flex-row items-center border-2 border-base-300 bg-base-300 rounded-full">
      <div class="absolute w-1/3 h-full rounded-full border-1 border-base-200 bg-base-100 brightness-200 left-0 [[data-theme=light]_&]:left-1/3 [[data-theme=dark]_&]:left-2/3 transition-[left]" />

      <button
        class="flex p-2 cursor-pointer w-1/3"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="system"
      >
        <.icon name="hero-computer-desktop-micro" class="size-4 opacity-75 hover:opacity-100" />
      </button>

      <button
        class="flex p-2 cursor-pointer w-1/3"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="light"
      >
        <.icon name="hero-sun-micro" class="size-4 opacity-75 hover:opacity-100" />
      </button>

      <button
        class="flex p-2 cursor-pointer w-1/3"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="dark"
      >
        <.icon name="hero-moon-micro" class="size-4 opacity-75 hover:opacity-100" />
      </button>
    </div>
    """
  end
end
