defmodule CantellaWeb.Settings.YourSettingsLive do
  @moduledoc """
  Each User's own settings, such as Completionist mode for the whole
  library and their Discogs username.
  """
  use CantellaWeb, :live_view

  alias Cantella.{Accounts, Discogs}
  alias Cantella.Discogs.{Collection, Completionist}
  alias CantellaWeb.Format

  on_mount {CantellaWeb.UserAuth, {:require, :view_library}}

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Discogs.subscribe()
    {:ok, socket |> assign(:page_title, "Your settings") |> load()}
  end

  defp load(socket) do
    scope = socket.assigns.current_scope

    socket
    |> assign(:settings, Completionist.settings(scope))
    |> assign(:borders, Cantella.Severity.borders?(scope))
    |> assign(:discogs, Collection.account(scope))
    |> assign(:discogs_configured, Discogs.configured?())
  end

  @impl true
  def handle_info({:discogs, :changed}, socket), do: {:noreply, load(socket)}

  @impl true
  def handle_event("password", %{"current" => current, "new" => new}, socket) do
    case Accounts.change_own_password(socket.assigns.current_scope, current, new) do
      {:ok, _} ->
        {:noreply,
         socket
         |> put_flash(:info, "Password changed. Log in with the new one.")
         |> redirect(to: ~p"/login")}

      {:error, :wrong_password} ->
        {:noreply, put_flash(socket, :error, "That isn't your current password.")}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "The new password needs 10 to 72 characters.")}
    end
  end

  def handle_event("borders", params, socket) do
    :ok = Cantella.Severity.set_borders(socket.assigns.current_scope, params["on"] == "true")
    {:noreply, socket |> put_flash(:info, "Saved.") |> load()}
  end

  def handle_event("completionist", params, socket) do
    :ok = Completionist.set(socket.assigns.current_scope, :library, nil, params["on"] == "true")
    {:noreply, socket |> put_flash(:info, "Saved.") |> load()}
  end

  def handle_event("discogs_username", %{"username" => username}, socket) do
    case Collection.set_username(socket.assigns.current_scope, username) do
      :ok ->
        {:noreply, socket |> put_flash(:info, "Saved.") |> load()}

      {:error, :invalid} ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "That isn't a Discogs username: letters, numbers, . _ and - only."
         )}
    end
  end

  def handle_event("discogs_refresh", _params, socket) do
    :ok = Collection.refresh_now(socket.assigns.current_scope)
    {:noreply, load(socket)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
      <.header>
        Your settings
        <:subtitle>Only for you; other Users keep their own.</:subtitle>
      </.header>

      <.form for={%{}} id="completionist-form" phx-change="completionist" class="space-y-1">
        <input type="hidden" name="on" value="false" />
        <label class="label cursor-pointer gap-3">
          <input
            type="checkbox"
            id="completionist-library"
            name="on"
            value="true"
            checked={@settings.library}
            class="toggle"
          />
          <span class="font-medium text-base-content">Completionist</span>
        </label>
        <p class="text-sm text-muted">
          Track every edition of each album on Discogs.
          <.info>
            Each edition counts as owned only when one of your Releases is linked to exactly it.
            Artists and albums can still be set On or Off on their own.
          </.info>
        </p>
      </.form>

      <section id="covers" class="mt-10 space-y-3">
        <h2 class="text-lg font-semibold">Covers</h2>
        <.form for={%{}} id="borders-form" phx-change="borders" class="space-y-1">
          <input type="hidden" name="on" value="false" />
          <label class="label cursor-pointer gap-3">
            <input
              type="checkbox"
              id="cover-borders"
              name="on"
              value="true"
              checked={@borders}
              class="toggle"
            />
            <span class="font-medium text-base-content">Show what needs doing as a border</span>
          </label>
          <p class="text-sm text-muted">
            A border round an album's cover or an artist's portrait, from yellow (a little to do) to
            red (a lot). Albums with nothing to do have none.
            <.info>
              Only your own view changes. What each album needs is still listed on its page, and
              in Needs you.
            </.info>
          </p>
        </.form>
      </section>

      <section id="accessibility" class="mt-10 space-y-3">
        <h2 class="text-lg font-semibold">Accessibility</h2>
        <div class="space-y-1">
          <label class="label cursor-pointer gap-3">
            <input
              type="checkbox"
              id="reduce-motion"
              class="toggle"
              phx-hook=".ReduceMotion"
              phx-update="ignore"
            />
            <span class="font-medium text-base-content">Stop animations</span>
          </label>
          <p class="text-sm text-muted">
            Turn off motion in this browser.
            <.info>
              Rising cards, chart draws, count ticks and transitions. Your operating system's
              reduce-motion setting still applies when this is off.
            </.info>
          </p>
        </div>
      </section>

      <section id="password" class="mt-10 space-y-3">
        <h2 class="text-lg font-semibold">Password</h2>
        <p class="text-sm text-muted">
          Changing it signs you out everywhere, so you log in again with the new one.
        </p>
        <.form for={%{}} id="password-form" phx-submit="password" class="flex flex-wrap gap-2">
          <input
            type="password"
            name="current"
            placeholder="Current password"
            class="input"
            autocomplete="current-password"
            required
          />
          <input
            type="password"
            name="new"
            placeholder="New password (10 characters or more)"
            class="input w-72"
            autocomplete="new-password"
            minlength="10"
            required
          />
          <button type="submit" class="btn">Change password</button>
        </.form>
      </section>

      <section id="discogs-account" class="mt-10 space-y-3">
        <h2 class="text-lg font-semibold">Your Discogs</h2>
        <p class="text-sm text-muted">
          Your Discogs username, to compare your collection and wantlist with the library.
          <.info>Only read, never changed.</.info>
        </p>
        <p :if={!@discogs_configured} id="discogs-not-connected" class="text-sm text-warning">
          Discogs isn't connected yet; an Admin can set it up in Integrations.
        </p>

        <.form for={%{}} id="discogs-username-form" phx-submit="discogs_username" class="flex gap-2">
          <input
            type="text"
            name="username"
            id="discogs-username"
            value={@discogs && @discogs.account.username}
            placeholder="Discogs username"
            class="input"
            autocomplete="off"
          />
          <button type="submit" class="btn">Save</button>
        </.form>

        <div :if={@discogs} id="discogs-collection-status" class="text-sm space-y-2">
          <p :if={@discogs.account.problem == "not_found"} class="text-warning">
            Discogs doesn't know the username {@discogs.account.username}.
          </p>
          <p :if={@discogs.account.problem == "private"} class="text-warning">
            {@discogs.account.username}'s collection and wantlist are private on Discogs, so
            Cantella can't read them. Make them public in your Discogs privacy settings.
          </p>
          <p :if={@discogs.account.problem == "collection_private"} class="text-warning">
            {@discogs.account.username}'s collection is private on Discogs, so Cantella can't read it.
          </p>
          <p :if={@discogs.account.problem == "wantlist_private"} class="text-warning">
            {@discogs.account.username}'s wantlist is private on Discogs, so Cantella can't read it.
          </p>
          <p :if={@discogs.account.refreshed_at && @discogs.account.problem != "not_found"}>
            {@discogs.collection} in your collection · {@discogs.wantlist} on your wantlist ·
            fetched {Format.datetime(@discogs.account.refreshed_at)}
          </p>
          <p :if={@discogs.fetching} id="discogs-fetching" class="text-muted">
            Fetching from Discogs…
          </p>
          <button
            :if={!@discogs.fetching && @discogs_configured}
            type="button"
            id="discogs-refresh"
            phx-click="discogs_refresh"
            class="btn btn-sm"
          >
            Refresh now
          </button>
        </div>
      </section>
    </Layouts.app>

    <script :type={Phoenix.LiveView.ColocatedHook} name=".ReduceMotion">
      export default {
        mounted() {
          this.onStorage = () => this.sync()
          this.sync()
          this.el.addEventListener("change", () => {
            this.el.dataset.reduceMotion = this.el.checked ? "true" : "false"
            this.el.dispatchEvent(new CustomEvent("phx:set-reduce-motion", {bubbles: true}))
          })
          window.addEventListener("storage", this.onStorage)
        },
        destroyed() {
          window.removeEventListener("storage", this.onStorage)
        },
        sync() {
          try {
            this.el.checked = localStorage.getItem("cantella:reduce-motion") === "true"
          } catch (_e) {
            this.el.checked = false
          }
        }
      }
    </script>
    """
  end
end
