defmodule SongOrbitWeb.Settings.YourSettingsLive do
  @moduledoc "Each User's own settings, such as Completionist mode for the whole library."
  use SongOrbitWeb, :live_view

  alias SongOrbit.Discogs.Completionist

  on_mount {SongOrbitWeb.UserAuth, {:require, :view_library}}

  @impl true
  def mount(_params, _session, socket) do
    {:ok, socket |> assign(:page_title, "Your settings") |> load()}
  end

  defp load(socket),
    do: assign(socket, :settings, Completionist.settings(socket.assigns.current_scope))

  @impl true
  def handle_event("completionist", params, socket) do
    :ok = Completionist.set(socket.assigns.current_scope, :library, nil, params["on"] == "true")
    {:noreply, socket |> put_flash(:info, "Saved.") |> load()}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket}>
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
        <p class="text-sm text-base-content/60">
          Track every edition of each album on Discogs, not just the album: each one counts as owned
          only when one of your Releases is linked to exactly it. Artists and albums can still be set
          On or Off on their own.
        </p>
      </.form>
    </Layouts.app>
    """
  end
end
