defmodule SongOrbitWeb.Catalogue.ConversionLive do
  @moduledoc "One Conversion (#37): each Copy as it's made, live."
  use SongOrbitWeb, :live_view

  alias SongOrbit.Conversion
  alias SongOrbitWeb.Format

  on_mount {SongOrbitWeb.UserAuth, {:require, :view_library}}

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    if connected?(socket), do: Conversion.subscribe(id)
    run = Conversion.get_run!(id)
    {:ok, socket |> assign(:page_title, "Conversion") |> assign(:run, run)}
  end

  @impl true
  def handle_info({:conversion, id}, socket),
    do: {:noreply, assign(socket, :run, Conversion.get_run!(id))}

  defp counts(run), do: Enum.frequencies_by(run.files, & &1.status)

  defp status_text(:running), do: "Converting…"
  defp status_text(:done), do: "Done"
  defp status_text(:failed), do: "Nothing could be converted"

  @impl true
  def render(assigns) do
    assigns = assign(assigns, :counts, counts(assigns.run))

    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket}>
      <.link
        :if={@run.release}
        navigate={~p"/releases/#{@run.release.id}"}
        class="text-sm text-base-content/70 hover:underline"
      >
        ← {@run.release.title}
      </.link>
      <.header>
        {Conversion.format_name(@run.format)} Copies in {@run.storage_root.name}
        <:subtitle>
          <span id="conversion-status" data-status={@run.status}>{status_text(@run.status)}</span>
          · {Map.get(@counts, :done, 0)} of {length(@run.files)} made
          <span :if={Map.get(@counts, :failed, 0) > 0} class="text-error">
            · {Map.get(@counts, :failed)} failed
          </span>
          <span :if={@run.encoder}>· {Conversion.encoder_name(@run.encoder)}</span>
          <span :if={@run.finished_at}>· finished {Format.datetime(@run.finished_at)}</span>
        </:subtitle>
      </.header>

      <ul id="conversion-files" class="divide-y divide-base-300 text-sm">
        <li
          :for={file <- @run.files}
          id={"conversion-file-#{file.id}"}
          data-status={file.status}
          class="flex flex-wrap items-baseline gap-2 py-2"
        >
          <.icon
            name={
              case file.status do
                :done -> "hero-check-circle"
                :failed -> "hero-x-circle"
                :pending -> "hero-clock"
              end
            }
            class={[
              "size-4 shrink-0",
              file.status == :done && "text-success",
              file.status == :failed && "text-error"
            ]}
          />
          <span class="font-mono text-xs">{file.relative_path}</span>
          <span :if={file.action == :copy} class="text-xs text-base-content/60">copied as it is</span>
          <span :if={file.error} class="w-full text-xs text-error">{file.error}</span>
        </li>
      </ul>
    </Layouts.app>
    """
  end
end
