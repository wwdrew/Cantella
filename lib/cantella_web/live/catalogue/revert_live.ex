defmodule CantellaWeb.Catalogue.RevertLive do
  @moduledoc """
  Undo and Revert for an Audio File or an Artist, as a page of its own
  (#169: a Release's happens in place on its page, so its old address sends
  on there). The work is `RevertComponent`'s.
  """
  use CantellaWeb, :live_view

  alias Cantella.Tagging.Revert

  on_mount {CantellaWeb.UserAuth, {:require, :edit_library}}

  @impl true
  def mount(%{"id" => id} = params, _session, %{assigns: %{live_action: :release}} = socket) do
    query = [panel: "revert"] ++ for(k <- ~w(undo), params[k], do: {k, params[k]})
    {:ok, push_navigate(socket, to: ~p"/releases/#{id}?#{query}")}
  end

  def mount(%{"id" => id}, _session, socket) do
    ref = {socket.assigns.live_action, id}
    subject = Revert.subject(ref)

    {:ok,
     socket
     |> assign(:page_title, "Revert #{subject.name}")
     |> assign(ref: ref, subject: subject, undo: nil)}
  end

  @impl true
  def handle_params(params, _uri, socket),
    do: {:noreply, assign(socket, :undo, params["undo"])}

  @impl true
  def handle_info({:revert_closed, how, message}, socket) do
    socket = if message, do: put_flash(socket, :info, message), else: socket
    _ = how
    {:noreply, push_navigate(socket, to: back_path(socket.assigns.ref))}
  end

  def handle_info({:revert_flash, kind, message}, socket),
    do: {:noreply, put_flash(socket, kind, message)}

  defp back_path({:release, id}), do: ~p"/releases/#{id}"
  defp back_path({:artist, id}), do: ~p"/artists/#{id}"
  defp back_path({:file, id}), do: ~p"/library/files/#{id}"

  @impl true
  def render(%{subject: _} = assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
      <.link navigate={back_path(@ref)} class="text-sm text-subtle hover:underline">
        ← {@subject.name}
      </.link>
      <.live_component
        module={CantellaWeb.Catalogue.RevertComponent}
        id="revert"
        scope={@current_scope}
        ref={@ref}
        undo={@undo}
      />
    </Layouts.app>
    """
  end

  def render(assigns), do: ~H""
end
