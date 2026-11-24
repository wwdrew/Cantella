defmodule CantellaWeb.Catalogue.ReleaseConvertLive do
  @moduledoc """
  Converting several Releases at once, such as every Release of an Artist
  or a selection from Releases, as a page of its own (#169: one Release is
  converted in place on its page, so its old address sends on there). The
  work is `ConvertComponent`'s.
  """
  use CantellaWeb, :live_view

  on_mount {CantellaWeb.UserAuth, {:require, :edit_library}}

  @impl true
  def mount(%{"id" => id}, _session, socket),
    do: {:ok, push_navigate(socket, to: ~p"/releases/#{id}?panel=convert")}

  def mount(params, _session, socket) do
    ids = (params["ids"] || "") |> String.split(",", trim: true) |> Enum.uniq()

    {:ok,
     socket
     |> assign(:page_title, "Convert #{length(ids)} Releases")
     |> assign(:ids, ids)}
  end

  @impl true
  def handle_info({:convert_closed, _how, message, path}, socket) do
    socket = if message, do: put_flash(socket, :info, message), else: socket
    {:noreply, push_navigate(socket, to: path || ~p"/releases")}
  end

  def handle_info({:convert_flash, kind, message}, socket),
    do: {:noreply, put_flash(socket, kind, message)}

  @impl true
  def render(%{ids: _} = assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
      <.live_component
        module={CantellaWeb.Catalogue.ConvertComponent}
        id="convert"
        scope={@current_scope}
        release_ids={@ids}
      />
    </Layouts.app>
    """
  end

  def render(assigns), do: ~H""
end
