defmodule CantellaWeb.Catalogue.BoxSetsLive do
  @moduledoc "Every box set, and the folders that look like one (Cantella.BoxSets)."
  use CantellaWeb, :live_view

  import CantellaWeb.BoxSetComponents

  alias Cantella.{Authorization, BoxSets}

  on_mount {CantellaWeb.UserAuth, {:require, :view_library}}

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(
       page_title: "Box sets",
       can_edit: Authorization.can?(socket.assigns.current_scope, :edit_library)
     )
     |> load()}
  end

  defp load(socket) do
    {:ok, boxes} = BoxSets.list(socket.assigns.current_scope)
    assign(socket, boxes: boxes, suggestions: BoxSets.suggestions())
  end

  @impl true
  def handle_event(event, %{"folder" => folder}, socket)
      when event in ["box-confirm", "box-dismiss"] do
    {kind, message, box_page} = answer(event, socket.assigns.current_scope, folder)
    socket = put_flash(socket, kind, message)

    {:noreply, if(box_page, do: push_navigate(socket, to: box_page), else: load(socket))}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
      <.header eyebrow="Albums" icon="hero-archive-box">
        Box sets
        <:subtitle>
          One boxed product holding several albums. To make one Cantella hasn't spotted, choose
          Select on the Albums page, tick its albums, and name the box.
        </:subtitle>
      </.header>

      <div :if={@suggestions != []} class="mb-6 space-y-2">
        <.box_suggestions suggestions={@suggestions} can_edit={@can_edit} />
      </div>

      <.empty :if={@boxes == []} id="box-sets-empty">
        No box sets yet.
      </.empty>
      <div class="space-y-2">
        <.box_set :for={box <- @boxes} box={box} />
      </div>
    </Layouts.app>
    """
  end
end
