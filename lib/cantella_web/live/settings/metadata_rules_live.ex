defmodule CantellaWeb.Settings.MetadataRulesLive do
  @moduledoc """
  Settings → Metadata rules (#169): how metadata is established across the
  library. How titles are written (Capitalisation) and the standing
  Policies that propose Tag Changes. Nothing in a file changes by itself;
  a difference is a Suggested value or a Tag Change to approve.
  """
  use CantellaWeb, :live_view

  alias Cantella.{Casing, Policies, TitleCase}

  on_mount {CantellaWeb.UserAuth, {:require, :manage_settings}}

  @sample "cowboys from hell (feat. the band) live at the fillmore"

  @impl true
  def mount(_params, _session, socket) do
    {:ok, socket |> assign(:page_title, "Metadata rules") |> assign(:sample, @sample) |> load()}
  end

  defp load(socket) do
    assign(socket,
      style: Casing.style(),
      exceptions: Enum.join(Casing.exceptions(), "\n"),
      policies: Policies.list()
    )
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

  def handle_event("enabled", %{"id" => id, "on" => on}, socket) do
    case Policies.set_enabled(socket.assigns.current_scope, id, on == "true") do
      :ok -> {:noreply, socket |> put_flash(:info, "Saved.") |> load()}
      {:error, _} -> {:noreply, put_flash(socket, :error, "Couldn't save that Policy.")}
    end
  end

  def handle_event("run", %{"id" => id}, socket) do
    case Policies.run(socket.assigns.current_scope, id) do
      {:ok, 0} ->
        {:noreply, socket |> put_flash(:info, "Nothing new to propose.") |> load()}

      {:ok, n} ->
        {:noreply,
         socket
         |> put_flash(
           :info,
           ngettext("Proposed 1 Tag Change.", "Proposed %{count} Tag Changes.", n)
         )
         |> load()}

      {:error, :disabled} ->
        {:noreply, put_flash(socket, :error, "Switch the Policy on first.")}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Couldn't run that Policy.")}
    end
  end

  defp shown(sample, :title, exceptions),
    do: TitleCase.convert(sample, String.split(exceptions, "\n", trim: true))

  defp shown(sample, :as_is, _exceptions), do: sample

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
      <.header>
        Metadata rules
        <:subtitle>
          How metadata is established across the library. Nothing is written until you accept it.
        </:subtitle>
      </.header>

      <section id="capitalisation" class="mt-8 space-y-4">
        <h2 class="text-lg font-semibold">Capitalisation</h2>
        <form id="capitalisation-style-form" phx-change="style" class="space-y-2 text-sm">
          <label class="flex items-center gap-2">
            <input
              type="radio"
              name="style"
              value="as_is"
              class="radio radio-sm"
              checked={@style == :as_is}
            /> Titles as the source has them
          </label>
          <label class="flex items-center gap-2">
            <input
              type="radio"
              name="style"
              value="title"
              class="radio radio-sm"
              checked={@style == :title}
            /> Title Case <span class="text-muted">(Cowboys From Hell)</span>
          </label>
        </form>

        <div :if={@style == :title} id="capitalisation-options" class="space-y-4">
          <.form
            for={%{}}
            id="capitalisation-exceptions-form"
            phx-submit="exceptions"
            class="space-y-2"
          >
            <label for="capitalisation-exceptions-text" class="text-sm font-medium">
              Exceptions
              <span class="font-normal text-muted">
                — spellings kept as written, one per line (deadmau5, k.d. lang)
              </span>
            </label>
            <textarea
              name="exceptions"
              id="capitalisation-exceptions-text"
              rows="3"
              spellcheck="false"
              class="textarea w-full font-mono text-sm"
            >{@exceptions}</textarea>
            <button class="btn btn-sm btn-primary">Save</button>
          </.form>

          <form phx-change="sample" class="space-y-1">
            <label for="capitalisation-sample-input" class="text-sm font-medium">Try it</label>
            <input
              type="text"
              name="sample"
              value={@sample}
              id="capitalisation-sample-input"
              phx-debounce="200"
              class="input w-full"
            />
            <p id="capitalisation-sample-result" class="text-sm">
              → <span class="font-medium">{shown(@sample, @style, @exceptions)}</span>
            </p>
          </form>
        </div>
      </section>

      <section id="policies-section" class="mt-10">
        <h2 class="text-lg font-semibold">Policies</h2>
        <ul id="policies" class="row-list mt-3">
          <li :for={policy <- @policies} id={"policy-#{policy.id}"} class="px-4 py-4 space-y-2">
            <div class="flex flex-wrap items-start justify-between gap-3">
              <div class="min-w-0 flex-1 space-y-1">
                <h2 class="font-semibold">{policy.name}</h2>
                <p class="text-sm text-muted">{policy.summary}</p>
                <p class="text-sm">
                  <span :if={policy.waiting > 0}>
                    {ngettext(
                      "1 Release waiting",
                      "%{count} Releases waiting",
                      policy.waiting
                    )}
                  </span>
                  <span :if={policy.waiting == 0} class="text-muted">Nothing waiting</span>
                  <span :if={policy.last_run_at} class="text-muted">
                    · last ran {Calendar.strftime(policy.last_run_at, "%d %b %Y %H:%M")}
                  </span>
                </p>
              </div>
              <div class="flex items-center gap-3 shrink-0">
                <label class="flex items-center gap-2 text-sm">
                  <input
                    type="checkbox"
                    id={"policy-#{policy.id}-toggle"}
                    class="toggle toggle-sm"
                    checked={policy.enabled}
                    phx-click="enabled"
                    phx-value-id={policy.id}
                    phx-value-on={to_string(!policy.enabled)}
                  /> On
                </label>
                <button
                  id={"policy-#{policy.id}-run"}
                  type="button"
                  class="btn btn-sm"
                  phx-click="run"
                  phx-value-id={policy.id}
                  disabled={!policy.enabled}
                >
                  Run now
                </button>
              </div>
            </div>
          </li>
        </ul>
      </section>
    </Layouts.app>
    """
  end
end
