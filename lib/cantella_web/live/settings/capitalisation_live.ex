defmodule CantellaWeb.Settings.CapitalisationLive do
  @moduledoc """
  Capitalisation settings (#169): whether album and track titles that
  sources suggest are offered in Title Case, and the spellings it keeps.
  Nothing in a file changes by itself; a title that differs is a Suggested
  value to accept.
  """
  use CantellaWeb, :live_view

  alias Cantella.{Casing, TitleCase}

  on_mount {CantellaWeb.UserAuth, {:require, :manage_settings}}

  @sample "cowboys from hell (feat. the band) live at the fillmore"

  @impl true
  def mount(_params, _session, socket) do
    {:ok, socket |> assign(:page_title, "Capitalisation") |> assign(:sample, @sample) |> load()}
  end

  defp load(socket) do
    assign(socket, style: Casing.style(), exceptions: Enum.join(Casing.exceptions(), "\n"))
  end

  @impl true
  def handle_event("style", %{"style" => style}, socket) do
    :ok = Casing.set_style(socket.assigns.current_scope, String.to_existing_atom(style))
    {:noreply, socket |> put_flash(:info, "Saved.") |> load()}
  end

  def handle_event("exceptions", %{"exceptions" => text}, socket) do
    :ok = Casing.set_exceptions(socket.assigns.current_scope, text)
    {:noreply, socket |> put_flash(:info, "Saved.") |> load()}
  end

  def handle_event("sample", %{"sample" => text}, socket),
    do: {:noreply, assign(socket, :sample, text)}

  defp shown(sample, :title, exceptions),
    do: TitleCase.convert(sample, String.split(exceptions, "\n", trim: true))

  defp shown(sample, :as_is, _exceptions), do: sample

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
      <.header>
        Capitalisation
        <:subtitle>
          How the titles that sources suggest are written. Your files only change when you accept a
          suggestion.
        </:subtitle>
      </.header>

      <section id="capitalisation-style" class="mt-8 space-y-2">
        <h2 class="text-lg font-semibold">Titles</h2>
        <p class="text-sm text-muted">
          Album titles, track titles and disc subtitles. Artist names, labels and genres are never changed.
        </p>
        <form id="capitalisation-style-form" phx-change="style" class="space-y-2 text-sm">
          <label class="flex items-center gap-2">
            <input
              type="radio"
              name="style"
              value="as_is"
              class="radio radio-sm"
              checked={@style == :as_is}
            /> As the source has them
          </label>
          <label class="flex items-center gap-2">
            <input
              type="radio"
              name="style"
              value="title"
              class="radio radio-sm"
              checked={@style == :title}
            /> Title Case
            <span class="text-muted">(every word starts with a capital: Cowboys From Hell)</span>
          </label>
        </form>
      </section>

      <section id="capitalisation-exceptions" class="mt-8 space-y-2">
        <h2 class="text-lg font-semibold">Exceptions</h2>
        <p class="text-sm text-muted">
          Spellings Title Case keeps exactly, one per line, such as <code>deadmau5</code>
          or <code>k.d. lang</code>. Words already in capitals ("MTV"), with a capital inside
          ("iPhone") or starting with a digit are kept anyway, and so is a "(feat. …)".
        </p>
        <.form for={%{}} id="capitalisation-exceptions-form" phx-submit="exceptions" class="space-y-2">
          <textarea
            name="exceptions"
            id="capitalisation-exceptions-text"
            rows="4"
            spellcheck="false"
            class="textarea w-full font-mono text-sm"
          >{@exceptions}</textarea>
          <button class="btn btn-sm btn-primary">Save</button>
        </.form>
      </section>

      <section id="capitalisation-sample" class="mt-8 space-y-2">
        <h2 class="text-lg font-semibold">Try it</h2>
        <form phx-change="sample">
          <input
            type="text"
            name="sample"
            value={@sample}
            id="capitalisation-sample-input"
            phx-debounce="200"
            class="input w-full"
          />
        </form>
        <p id="capitalisation-sample-result" class="text-sm">
          → <span class="font-medium">{shown(@sample, @style, @exceptions)}</span>
        </p>
      </section>
    </Layouts.app>
    """
  end
end
