defmodule SongOrbitWeb.Layouts do
  @moduledoc """
  This module holds layouts and related functionality
  used by your application.
  """
  use SongOrbitWeb, :html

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
    ~H"""
    <header class="flex items-center gap-4 border-b border-base-300 px-4 py-2 sm:px-6">
      <.link navigate={~p"/"} class="flex items-center gap-2 font-semibold tracking-tight">
        <.icon name="hero-musical-note" class="size-5 text-primary" /> SongOrbit
      </.link>
      <nav :if={@current_scope} class="flex items-center gap-1 text-sm">
        <.link
          :if={SongOrbit.Authorization.can?(@current_scope, :view_library)}
          id="nav-files"
          navigate={~p"/library/files"}
          class="rounded px-2 py-1 hover:bg-base-200"
        >
          Files
        </.link>
        <.link
          :if={SongOrbit.Authorization.can?(@current_scope, :manage_users)}
          id="nav-users"
          navigate={~p"/admin/users"}
          class="rounded px-2 py-1 hover:bg-base-200"
        >
          Users
        </.link>
        <.link
          :if={SongOrbit.Authorization.can?(@current_scope, :manage_storage_roots)}
          id="nav-storage-roots"
          navigate={~p"/settings/storage-roots"}
          class="rounded px-2 py-1 hover:bg-base-200"
        >
          Storage Roots
        </.link>
      </nav>
      <div class="ml-auto flex items-center gap-3 text-sm">
        <span :if={@current_scope} id="current-user" class="text-base-content/70">
          {@current_scope.user.username}
          <span class="ml-1 rounded bg-base-200 px-1.5 py-0.5 text-xs">
            {@current_scope.user.role}
          </span>
        </span>
        <.link
          :if={@current_scope}
          id="log-out"
          href={~p"/logout"}
          method="delete"
          class="rounded px-2 py-1 hover:bg-base-200"
        >
          Log out
        </.link>
        <.theme_toggle />
      </div>
    </header>

    <main class={["px-4 py-8 sm:px-6 lg:px-8", @socket && "pb-24"]}>
      <div class="mx-auto max-w-5xl space-y-4">
        {render_slot(@inner_block)}
      </div>
    </main>

    {@socket && @current_scope &&
      live_render(@socket, SongOrbitWeb.ActivityLive, id: "activity", sticky: true)}

    <.flash_group flash={@flash} />
    """
  end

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
          <.icon name="hero-musical-note" class="size-5 text-primary" /> SongOrbit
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
