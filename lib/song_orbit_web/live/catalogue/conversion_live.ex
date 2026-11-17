defmodule SongOrbitWeb.Catalogue.ConversionLive do
  @moduledoc """
  Conversions approved together (#37): each Release's Copies as they're
  made, live, with Cancel for the ones not yet started.
  """
  use SongOrbitWeb, :live_view

  alias SongOrbit.{Authorization, Conversion}
  alias SongOrbitWeb.Format

  on_mount {SongOrbitWeb.UserAuth, {:require, :view_library}}

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    case Conversion.get_batch(id) do
      [] ->
        {:ok,
         socket
         |> put_flash(:error, "That Conversion isn't there.")
         |> push_navigate(to: ~p"/releases")}

      runs ->
        if connected?(socket), do: Conversion.subscribe(id)
        {:ok, assign(socket, page_title: "Conversion", batch_id: id, runs: runs)}
    end
  end

  @impl true
  def handle_info({:conversion, _id}, socket),
    do: {:noreply, assign(socket, :runs, Conversion.get_batch(socket.assigns.batch_id))}

  @impl true
  def handle_event("cancel", _params, socket) do
    :ok = Conversion.cancel(socket.assigns.current_scope, socket.assigns.batch_id)

    {:noreply,
     socket
     |> put_flash(:info, "Cancelled: what isn't made yet won't be.")
     |> assign(:runs, Conversion.get_batch(socket.assigns.batch_id))}
  end

  defp status_text(:running), do: "Converting…"
  defp status_text(:done), do: "Done"
  defp status_text(:cancelled), do: "Cancelled"
  defp status_text(:failed), do: "Nothing could be converted"

  defp batch_status(runs) do
    statuses = Enum.map(runs, & &1.status)

    cond do
      :running in statuses -> :running
      :done in statuses -> :done
      :cancelled in statuses -> :cancelled
      true -> :failed
    end
  end

  @impl true
  def render(assigns) do
    files = Enum.flat_map(assigns.runs, & &1.files)
    counts = Enum.frequencies_by(files, & &1.status)
    first = hd(assigns.runs)

    assigns =
      assign(assigns,
        first: first,
        total: length(files),
        counts: counts,
        status: batch_status(assigns.runs)
      )

    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket}>
      <.link
        :if={match?([_], @runs) and @first.release}
        navigate={~p"/releases/#{@first.release.id}"}
        class="text-sm text-base-content/70 hover:underline"
      >
        ← {@first.release.title}
      </.link>
      <.header>
        {Conversion.format_name(@first.format)} Copies in {@first.storage_root.name}
        <:subtitle>
          <span id="conversion-status" data-status={@status}>{status_text(@status)}</span>
          · {Map.get(@counts, :done, 0)} of {@total} made
          <span :if={Map.get(@counts, :failed, 0) > 0} class="text-error">
            · {Map.get(@counts, :failed)} failed
          </span>
          <span :if={Map.get(@counts, :cancelled, 0) > 0}>
            · {Map.get(@counts, :cancelled)} cancelled
          </span>
          <span :if={@first.encoder}>· {Conversion.encoder_name(@first.encoder)}</span>
        </:subtitle>
        <:actions>
          <button
            :if={@status == :running and Authorization.can?(@current_scope, :edit_library)}
            id="conversion-cancel"
            phx-click="cancel"
            data-confirm="Stop converting? Copies already made stay."
            class="btn btn-sm"
          >
            Cancel
          </button>
        </:actions>
      </.header>

      <progress
        class="progress progress-primary w-full"
        value={@total - Map.get(@counts, :pending, 0)}
        max={max(@total, 1)}
      />

      <section :for={run <- @runs} id={"conversion-#{run.id}"} class="mt-6">
        <h3 :if={length(@runs) > 1} class="font-medium">
          <.link :if={run.release} navigate={~p"/releases/#{run.release.id}"} class="hover:underline">
            {run.release.title}
          </.link>
          <span class="text-sm font-normal text-base-content/60">
            · {status_text(run.status)}
            <span :if={run.finished_at}>· {Format.datetime(run.finished_at)}</span>
          </span>
        </h3>
        <ul class="conversion-files divide-y divide-base-300 text-sm">
          <li
            :for={file <- run.files}
            id={"conversion-file-#{file.id}"}
            data-status={file.status}
            class="flex flex-wrap items-baseline gap-2 py-2"
          >
            <.icon
              name={
                case file.status do
                  :done -> "hero-check-circle"
                  :failed -> "hero-x-circle"
                  :cancelled -> "hero-minus-circle"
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
            <span :if={file.action == :copy} class="text-xs text-base-content/60">
              copied as it is
            </span>
            <span :if={file.error} class="w-full text-xs text-error">{file.error}</span>
          </li>
        </ul>
      </section>
    </Layouts.app>
    """
  end
end
