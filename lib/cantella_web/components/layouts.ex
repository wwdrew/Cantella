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

  attr :nav, :map, default: %{}, doc: "the sidebar's counts, from `CantellaWeb.NavCounts`"

  attr :wide, :boolean,
    default: false,
    doc: "use the whole width, not a centred column with space at the sides"

  slot :inner_block, required: true

  def app(assigns) do
    assigns = assign(assigns, :view, assigns.socket && assigns.socket.view)

    ~H"""
    <div class="drawer lg:drawer-open">
      <input id="nav-drawer" type="checkbox" class="drawer-toggle" />

      <div class="drawer-content flex min-h-screen flex-col lg:py-3 lg:pr-3">
        <div class="relative isolate flex flex-1 flex-col overflow-hidden bg-base-100 lg:rounded-2xl lg:border lg:border-base-300">
          <div class="page-glow" aria-hidden="true" />

          <header class="sticky top-0 z-30 flex items-center gap-3 border-b border-base-300 bg-base-200/90 px-4 py-2 backdrop-blur lg:hidden">
            <label
              for="nav-drawer"
              class="btn btn-ghost btn-sm btn-square"
              aria-label="Open navigation"
            >
              <.icon name="hero-bars-3" class="size-5" />
            </label>
            <span class="font-semibold tracking-tight">Cantella</span>
          </header>

          <main class={["flex-1 px-4 py-6 sm:px-6 lg:px-8", @socket && "pb-24"]}>
            <div class={["space-y-4", !@wide && "mx-auto max-w-7xl"]}>
              <%= if settings?(@view) do %>
                <div class="grid gap-6 lg:grid-cols-[13rem_1fr]">
                  <.settings_nav current_scope={@current_scope} view={@view} />
                  <div class="min-w-0 space-y-4">{render_slot(@inner_block)}</div>
                </div>
              <% else %>
                {render_slot(@inner_block)}
              <% end %>
            </div>
          </main>
        </div>
      </div>

      <div class="drawer-side z-50 lg:overflow-visible">
        <label for="nav-drawer" class="drawer-overlay" aria-label="Close navigation"></label>
        <.sidebar current_scope={@current_scope} view={@view} socket={@socket} nav={@nav} />
      </div>
    </div>

    {@socket && @current_scope &&
      live_render(@socket, CantellaWeb.ActivityLive, id: "activity", sticky: true)}

    <.flash_group flash={@flash} />
    """
  end

  @settings [
    CantellaWeb.Settings.YourSettingsLive,
    CantellaWeb.Settings.IntegrationsLive,
    CantellaWeb.Settings.StorageRootsLive,
    CantellaWeb.Settings.AcquisitionLive,
    CantellaWeb.Settings.DownloadRulesLive,
    CantellaWeb.Settings.ConversionLive,
    CantellaWeb.Settings.RipsLive,
    CantellaWeb.Settings.ReplayGainLive,
    CantellaWeb.Settings.MetadataRulesLive,
    CantellaWeb.Admin.UsersLive
  ]

  defp settings?(view), do: view in @settings

  attr :current_scope, :map, required: true
  attr :view, :atom, required: true
  attr :socket, :any, required: true
  attr :nav, :map, required: true

  # Spec §10, as BookOrbit lays it out (#169): what you browse, what's new
  # and coming, then the managing, which folds away. Settings are one page
  # behind the cog at the foot.
  defp sidebar(assigns) do
    ~H"""
    <aside
      id="sidebar"
      class={[
        "flex min-h-full w-64 flex-col gap-5 bg-base-200 px-3 py-4 transition-[width,padding,translate]! duration-300 ease-out",
        "lg:sticky lg:top-3 lg:m-3 lg:h-[calc(100dvh-1.5rem)] lg:min-h-0 lg:overflow-y-auto lg:overflow-x-hidden lg:rounded-2xl lg:border lg:border-base-300 lg:shadow-xl",
        "lg:collapsed:w-[4.25rem] lg:collapsed:px-2"
      ]}
    >
      <.sidebar_top />

      <nav :if={@current_scope} class="flex flex-1 flex-col gap-5 text-sm">
        <ul class="space-y-0.5">
          <.nav_item
            label="Search"
            id="nav-search"
            icon="hero-magnifying-glass"
            navigate={~p"/search"}
            active={@view == CantellaWeb.Catalogue.SearchLive}
          >
            Search
            <:badge><kbd class="kbd kbd-xs">⌘K</kbd></:badge>
          </.nav_item>
          <.nav_item
            label="Overview"
            id="nav-overview"
            icon="hero-squares-2x2"
            navigate={~p"/"}
            active={@view == CantellaWeb.OverviewLive}
          >
            Overview
          </.nav_item>
        </ul>

        <.browse_nav current_scope={@current_scope} view={@view} socket={@socket} nav={@nav} />

        <.discover_nav current_scope={@current_scope} view={@view} socket={@socket} nav={@nav} />

        <.manage_nav current_scope={@current_scope} view={@view} />
      </nav>

      <.sidebar_footer current_scope={@current_scope} view={@view} />
    </aside>
    """
  end

  attr :current_scope, :map, required: true
  attr :view, :atom, required: true

  # The Settings page's own sections, beside each of them.
  defp settings_nav(assigns) do
    ~H"""
    <nav id="settings-nav" class="text-sm" aria-label="Settings">
      <p class="px-2 pb-2 text-xs font-semibold uppercase tracking-wider text-faint">Settings</p>
      <ul class="space-y-0.5">
        <.nav_item
          label="You"
          id="nav-your-settings"
          icon="hero-user-circle"
          navigate={~p"/settings/you"}
          active={@view == CantellaWeb.Settings.YourSettingsLive}
        >
          You
        </.nav_item>
        <.nav_item
          :if={can?(@current_scope, :manage_settings)}
          label="Integrations"
          id="nav-integrations"
          icon="hero-puzzle-piece"
          navigate={~p"/settings/integrations"}
          active={@view == CantellaWeb.Settings.IntegrationsLive}
        >
          Integrations
        </.nav_item>
        <.nav_item
          :if={can?(@current_scope, :manage_storage_roots)}
          label="Storage Roots"
          id="nav-storage-roots"
          icon="hero-server-stack"
          navigate={~p"/settings/storage-roots"}
          active={@view == CantellaWeb.Settings.StorageRootsLive}
        >
          Storage Roots
        </.nav_item>
        <.nav_item
          :if={can?(@current_scope, :manage_settings)}
          label="Acquisition"
          id="nav-acquisition"
          icon="hero-cloud-arrow-down"
          navigate={~p"/settings/acquisition"}
          active={@view == CantellaWeb.Settings.AcquisitionLive}
        >
          Acquisition
        </.nav_item>
        <.nav_item
          :if={can?(@current_scope, :manage_settings)}
          label="Download Rules"
          id="nav-download-rules"
          icon="hero-adjustments-horizontal"
          navigate={~p"/settings/download-rules"}
          active={@view == CantellaWeb.Settings.DownloadRulesLive}
        >
          Download Rules
        </.nav_item>
        <.nav_item
          :if={can?(@current_scope, :manage_settings)}
          label="Conversion"
          id="nav-conversion"
          icon="hero-arrow-path-rounded-square"
          navigate={~p"/settings/conversion"}
          active={@view == CantellaWeb.Settings.ConversionLive}
        >
          Conversion
        </.nav_item>
        <.nav_item
          :if={can?(@current_scope, :manage_settings)}
          label="Rip verification"
          id="nav-rips"
          icon="hero-check-badge"
          navigate={~p"/settings/rips"}
          active={@view == CantellaWeb.Settings.RipsLive}
        >
          Rip verification
        </.nav_item>
        <.nav_item
          :if={can?(@current_scope, :manage_settings)}
          label="ReplayGain"
          id="nav-replaygain"
          icon="hero-speaker-wave"
          navigate={~p"/settings/replaygain"}
          active={@view == CantellaWeb.Settings.ReplayGainLive}
        >
          ReplayGain
        </.nav_item>
        <.nav_item
          :if={can?(@current_scope, :manage_settings)}
          label="Metadata rules"
          id="nav-metadata-rules"
          icon="hero-adjustments-horizontal"
          navigate={~p"/settings/metadata-rules"}
          active={@view == CantellaWeb.Settings.MetadataRulesLive}
        >
          Metadata rules
        </.nav_item>
        <.nav_item
          :if={can?(@current_scope, :manage_settings)}
          label="Backups"
          id="nav-backups"
          icon="hero-circle-stack"
          navigate={~p"/settings/backups"}
          active={@view == CantellaWeb.Settings.BackupLive}
        >
          Backups
        </.nav_item>
        <.nav_item
          :if={can?(@current_scope, :manage_users)}
          label="Users"
          id="nav-users"
          icon="hero-users"
          navigate={~p"/admin/users"}
          active={@view == CantellaWeb.Admin.UsersLive}
        >
          Users
        </.nav_item>
      </ul>
    </nav>
    """
  end

  attr :id, :string, required: true
  attr :title, :string, required: true
  slot :inner_block, required: true

  # A heading that folds its items away; each browser remembers which are folded.
  defp nav_section(assigns) do
    ~H"""
    <details id={"nav-section-#{@id}"} class="group" open phx-hook=".NavSection">
      <summary class={[
        "flex cursor-pointer list-none items-center justify-between px-2 pb-1 text-xs font-semibold uppercase tracking-wider text-faint hover:text-muted [&::-webkit-details-marker]:hidden",
        "lg:collapsed:pointer-events-none lg:collapsed:mx-2 lg:collapsed:mb-2 lg:collapsed:h-px lg:collapsed:overflow-hidden lg:collapsed:bg-base-300 lg:collapsed:p-0"
      ]}>
        <span class="whitespace-nowrap transition-opacity duration-200 lg:collapsed:opacity-0">
          {@title}
        </span>
        <.icon
          name="hero-chevron-down-mini"
          class="size-4 transition-[transform,opacity] group-[:not([open])]:-rotate-90 lg:collapsed:opacity-0"
        />
      </summary>
      <ul class="space-y-0.5">{render_slot(@inner_block)}</ul>
    </details>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".NavSection">
      export default {
        key() { return "cantella:" + this.el.id },
        mounted() {
          try { if (localStorage.getItem(this.key()) === "closed") this.el.open = false } catch (_e) {}
          this.el.addEventListener("toggle", () => {
            try { localStorage.setItem(this.key(), this.el.open ? "open" : "closed") } catch (_e) {}
          })
        },
        updated() {
          try { if (localStorage.getItem(this.key()) === "closed") this.el.open = false } catch (_e) {}
        }
      }
    </script>
    """
  end

  attr :id, :string, default: nil
  attr :icon, :string, required: true
  attr :label, :string, default: nil, doc: "the tooltip, for when the sidebar is folded"
  attr :navigate, :string, required: true
  attr :active, :boolean, default: false
  attr :count, :integer, default: nil, doc: "shown at the item's end, when above 0"
  slot :inner_block, required: true
  slot :badge, doc: "shown at the item's end"

  defp nav_item(assigns) do
    ~H"""
    <li>
      <.link
        id={@id}
        navigate={@navigate}
        aria-current={@active && "page"}
        title={@label}
        class={[
          "relative flex items-center gap-3 rounded-lg px-2 py-1.5 transition-[colors,gap] duration-300 lg:collapsed:justify-center lg:collapsed:gap-0",
          if(@active,
            do:
              "bg-primary/10 font-medium text-primary before:absolute before:inset-y-1.5 before:-left-3 before:w-0.5 before:rounded-full before:bg-primary",
            else: "text-subtle hover:bg-base-300/60 hover:text-base-content"
          )
        ]}
      >
        <.icon name={@icon} class="size-5 shrink-0" />
        <span class="flex-1 truncate transition-[opacity,max-width,flex] duration-300 lg:collapsed:max-w-0 lg:collapsed:flex-none lg:collapsed:opacity-0">
          {render_slot(@inner_block)}
        </span>
        <span
          :if={(@count || 0) > 0}
          class="text-xs tabular-nums text-muted transition-opacity duration-200 lg:collapsed:hidden lg:collapsed:opacity-0"
        >
          {compact(@count)}
        </span>
        <span
          :if={@badge != []}
          class="transition-opacity duration-200 lg:collapsed:hidden lg:collapsed:opacity-0"
        >
          {render_slot(@badge)}
        </span>
      </.link>
    </li>
    """
  end

  # 1,400 as 1.4K, as BookOrbit shows its counts.
  defp compact(n) when n >= 10_000, do: "#{div(n, 1000)}K"

  defp compact(n) when n >= 1000,
    do: "#{:erlang.float_to_binary(n / 1000, decimals: 1) |> String.trim_trailing(".0")}K"

  defp compact(n), do: "#{n}"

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
        <p :if={@subtitle} class="mt-1 text-sm text-subtle">{@subtitle}</p>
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

  defp sidebar_top(assigns) do
    ~H"""
    <div class="flex items-center gap-2 lg:collapsed:flex-col lg:collapsed:items-center">
      <.link
        navigate={~p"/"}
        class="flex min-w-0 flex-1 items-center gap-3 px-1 transition-[gap] duration-300 lg:collapsed:flex-none lg:collapsed:justify-center lg:collapsed:gap-0 lg:collapsed:px-0"
      >
        <span class="grid size-9 shrink-0 place-items-center rounded-xl bg-primary text-primary-content shadow-[0_0_24px_-4px_var(--color-primary)]">
          <.icon name="hero-musical-note" class="size-5" />
        </span>
        <span class="truncate text-lg font-semibold tracking-tight transition-[opacity,max-width] duration-300 lg:collapsed:max-w-0 lg:collapsed:opacity-0">
          Cantella
        </span>
      </.link>
      <button
        id="sidebar-toggle"
        type="button"
        phx-click={JS.dispatch("cantella:toggle-sidebar")}
        class="btn btn-ghost btn-sm btn-square hidden text-muted lg:inline-flex"
        aria-label="Fold the sidebar"
        title="Fold or unfold the sidebar"
      >
        <.icon
          name="hero-chevron-double-left"
          class="size-4 transition-transform duration-300 collapsed:rotate-180"
        />
      </button>
    </div>
    """
  end

  attr :current_scope, :any, required: true
  attr :view, :any, required: true
  attr :socket, :any, required: true
  attr :nav, :any, required: true

  defp browse_nav(assigns) do
    ~H"""
    <.nav_section :if={can?(@current_scope, :view_library)} id="browse" title="Browse">
      <.nav_item
        label="Artists"
        id="nav-artists"
        icon="hero-user-group"
        navigate={~p"/artists"}
        active={
          @view in [
            CantellaWeb.Catalogue.ArtistsLive,
            CantellaWeb.Catalogue.ArtistLive,
            CantellaWeb.AddArtistLive
          ]
        }
      >
        Artists
        <:badge :if={@socket}>
          {live_render(@socket, CantellaWeb.LibraryCountLive,
            id: "nav-count-artists-live",
            session: %{"kind" => "artists"},
            sticky: true,
            container: {:span, class: "contents"}
          )}
        </:badge>
      </.nav_item>
      <.nav_item
        label="Albums"
        id="nav-releases"
        icon="hero-rectangle-stack"
        navigate={~p"/releases"}
        active={@view in [CantellaWeb.Catalogue.ReleasesLive, CantellaWeb.Catalogue.ReleaseLive]}
      >
        Albums
        <:badge :if={@socket}>
          {live_render(@socket, CantellaWeb.LibraryCountLive,
            id: "nav-count-albums-live",
            session: %{"kind" => "albums"},
            sticky: true,
            container: {:span, class: "contents"}
          )}
        </:badge>
      </.nav_item>
      <.nav_item
        label="Your Discogs"
        id="nav-your-discogs"
        icon="hero-circle-stack"
        navigate={~p"/your-discogs"}
        active={@view == CantellaWeb.Catalogue.YourDiscogsLive}
        count={@nav[:discogs]}
      >
        Your Discogs
      </.nav_item>
    </.nav_section>
    """
  end

  attr :current_scope, :any, required: true
  attr :view, :any, required: true
  attr :socket, :any, required: true
  attr :nav, :any, required: true

  defp discover_nav(assigns) do
    ~H"""
    <.nav_section :if={can?(@current_scope, :view_library)} id="discover" title="Discover">
      <.nav_item
        label="Discover"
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
      <.nav_item
        label="Wanted"
        id="nav-wanted"
        icon="hero-star"
        navigate={~p"/wanted"}
        active={@view == CantellaWeb.WantedLive}
        count={@nav[:wanted]}
      >
        Wanted
      </.nav_item>
      <.nav_item
        label="Downloads"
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
        count={@nav[:downloads]}
      >
        Downloads
      </.nav_item>
    </.nav_section>
    """
  end

  attr :current_scope, :any, required: true
  attr :view, :any, required: true

  defp manage_nav(assigns) do
    ~H"""
    <.nav_section :if={can?(@current_scope, :view_library)} id="manage" title="Manage">
      <.nav_item
        label="Metadata"
        id="nav-metadata"
        icon="hero-tag"
        navigate={~p"/metadata"}
        active={
          @view in [
            CantellaWeb.MetadataLive,
            CantellaWeb.MetadataFillLive,
            CantellaWeb.Catalogue.RipsLive,
            CantellaWeb.Catalogue.ReplayGainLive,
            CantellaWeb.Catalogue.ArtworkLive,
            CantellaWeb.Catalogue.ArtworkFixLive,
            CantellaWeb.Catalogue.SuggestedValuesLive,
            CantellaWeb.Catalogue.EditionsLive,
            CantellaWeb.Catalogue.AcoustIDDoubtfulLive,
            CantellaWeb.Catalogue.DiscogsCandidatesLive
          ]
        }
      >
        Metadata
      </.nav_item>
      <.nav_item
        label="Files"
        id="nav-files"
        icon="hero-folder"
        navigate={~p"/library/files"}
        active={
          @view in [
            CantellaWeb.Library.AudioFilesLive,
            CantellaWeb.Library.AudioFileLive,
            CantellaWeb.Library.ImportLive,
            CantellaWeb.RecycleBinLive,
            CantellaWeb.Renaming.RenamesLive,
            CantellaWeb.Renaming.RenameLive,
            CantellaWeb.Catalogue.CopiesLive
          ]
        }
      >
        Files
      </.nav_item>
      <.nav_item
        :if={can?(@current_scope, :edit_library)}
        label="Import"
        id="nav-import"
        icon="hero-arrow-up-tray"
        navigate={~p"/library/import"}
        active={@view == CantellaWeb.Library.ImportLive}
      >
        Import
      </.nav_item>
      <.nav_item
        label="Tag History"
        id="nav-tag-history"
        icon="hero-clock"
        navigate={~p"/tags/history"}
        active={@view in [CantellaWeb.Tagging.TagHistoryLive, CantellaWeb.Tagging.TagChangeLive]}
      >
        Tag History
      </.nav_item>
      <.nav_item
        label="Activity & Jobs"
        id="nav-activity"
        icon="hero-queue-list"
        navigate={~p"/activity"}
        active={@view == CantellaWeb.ActivityJobsLive}
      >
        Activity & Jobs
      </.nav_item>
    </.nav_section>
    """
  end

  attr :current_scope, :any, required: true
  attr :view, :any, required: true

  defp sidebar_footer(assigns) do
    ~H"""
    <div
      :if={@current_scope}
      class="flex items-center gap-2 border-t border-base-300 px-1 pt-3 lg:collapsed:flex-col"
    >
      <div class="dropdown dropdown-top">
        <div
          id="current-user"
          tabindex="0"
          role="button"
          class="grid size-8 place-items-center rounded-full bg-base-300 text-xs font-semibold uppercase ring-1 ring-primary/40"
          title={@current_scope.user.username}
        >
          {String.first(@current_scope.user.username)}
        </div>
        <ul
          tabindex="0"
          class="dropdown-content menu z-40 mb-2 w-48 rounded-box border border-base-300 bg-base-200 p-2 shadow-lg"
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
      <.link
        id="nav-settings"
        navigate={~p"/settings/you"}
        aria-current={settings?(@view) && "page"}
        class={[
          "btn btn-ghost btn-sm btn-square",
          settings?(@view) && "text-primary"
        ]}
        title="Settings"
      >
        <.icon name="hero-cog-6-tooth" class="size-5" />
      </.link>
      <div class="ml-auto transition-opacity duration-200 lg:collapsed:hidden lg:collapsed:opacity-0">
        <.theme_toggle />
      </div>
    </div>
    """
  end
end
