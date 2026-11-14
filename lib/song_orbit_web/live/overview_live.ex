defmodule SongOrbitWeb.OverviewLive do
  use SongOrbitWeb, :live_view

  @impl true
  def mount(_params, _session, socket) do
    {:ok, assign(socket, :page_title, "Overview")}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket}>
      <.header>
        Overview
        <:subtitle>The dashboard comes later. For now, Files lists everything scanned.</:subtitle>
      </.header>
    </Layouts.app>
    """
  end
end
