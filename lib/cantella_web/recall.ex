defmodule CantellaWeb.Recall do
  @moduledoc """
  Fills a page's slow assigns from `Cantella.Recent`: the last answer at
  once, then the fresh one when it's ready.

  On the first, static render a page with no earlier answer leaves the
  assign nil, to be drawn as loading, rather than work it out twice over.
  """

  use Phoenix.Component

  import Phoenix.LiveView

  alias CantellaWeb.Layouts

  alias Cantella.Recent

  @doc "Assigns `name` for a page that's opening."
  def recall(socket, name, key, fun) do
    case Recent.get(key) do
      {:ok, value} ->
        socket = assign(socket, name, value)

        if connected?(socket),
          do: start_async(socket, {:recall, name}, fn -> Recent.run(key, fun) end),
          else: socket

      :none ->
        assign(socket, name, if(connected?(socket), do: Recent.run(key, fun)))
    end
  end

  @doc """
  For a page whose whole body comes from one answer: `apply` turns it into
  assigns. `ready?` is false while there's nothing to show yet.
  """
  def recall_page(socket, key, fun, apply) do
    case Recent.get(key) do
      {:ok, value} ->
        socket = put_page(socket, value, apply)

        if connected?(socket),
          do: start_async(socket, :recall_page, fn -> Recent.run(key, fun) end),
          else: socket

      :none ->
        if connected?(socket),
          do: put_page(socket, Recent.run(key, fun), apply),
          else: assign(socket, :ready?, false)
    end
  end

  @doc "As `recompute/4`, for a whole page."
  def recompute_page(socket, key, fun, apply) do
    socket
    |> cancel_async(:recall_page)
    |> put_page(Recent.run(key, fun), apply)
  end

  @doc """
  Takes a fresh answer from behind the page. One that changes nothing is
  left alone, so it doesn't undo what's been ticked meanwhile.
  """
  def refreshed_page(socket, value, apply) do
    if value == socket.assigns.recalled, do: socket, else: put_page(socket, value, apply)
  end

  defp put_page(socket, value, apply),
    do: socket |> apply.(value) |> assign(recalled: value, ready?: true)

  attr :flash, :map, required: true
  attr :current_scope, :any, required: true
  attr :socket, :any, required: true
  attr :nav, :any, default: nil

  @doc "What a page shows before its first answer."
  def loading_page(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={@nav}>
      <p id="page-loading" class="text-sm text-muted" aria-live="polite">
        <span class="loading loading-spinner loading-sm"></span> Looking through your library…
      </p>
    </Layouts.app>
    """
  end

  @doc """
  Assigns `name` worked out now, after something changed. A refresh still
  under way from before the change is dropped, so it can't overwrite this.
  """
  def recompute(socket, name, key, fun) do
    socket
    |> cancel_async({:recall, name})
    |> assign(name, Recent.run(key, fun))
  end
end
