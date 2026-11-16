defmodule SongOrbitWeb.Catalogue.ReleaseConvertLive do
  @moduledoc """
  Converting a Release (#37): the Editor picks a Storage Root and a
  format, previews each Copy (converted, copied as it is, or skipped and
  why) against the root's free space, then converts.
  """
  use SongOrbitWeb, :live_view

  alias SongOrbit.{Catalogue, Conversion, Library}
  alias SongOrbitWeb.Format

  on_mount {SongOrbitWeb.UserAuth, {:require, :edit_library}}

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    scope = socket.assigns.current_scope

    case Catalogue.get_release(scope, id) do
      {:ok, release} ->
        {:ok, roots} = Library.list_storage_roots(scope)

        {:ok,
         socket
         |> assign(:page_title, "Convert #{release.title}")
         |> assign(:release, release)
         |> assign(:roots, roots)
         |> assign(:root_id, default_root(roots, release))
         |> assign(:format, "aac")
         |> preview()}

      {:error, _} ->
        {:ok,
         socket
         |> put_flash(:error, "That Release isn't in the catalogue.")
         |> push_navigate(to: ~p"/releases")}
    end
  end

  # The first Storage Root holding none of the Release's files.
  defp default_root(roots, release) do
    used = for t <- release.tracks, f <- t.audio_files, into: MapSet.new(), do: f.storage_root_id
    root = Enum.find(roots, &(not MapSet.member?(used, &1.id))) || List.first(roots)
    root && root.id
  end

  @impl true
  def handle_event("change", params, socket) do
    {:noreply,
     socket
     |> assign(:root_id, params["root"] || socket.assigns.root_id)
     |> assign(:format, params["format"] || socket.assigns.format)
     |> preview()}
  end

  def handle_event("convert", _params, socket) do
    %{current_scope: scope, release: release} = socket.assigns
    # Planned afresh, so it reflects the disk as it is now.
    socket = preview(socket)

    case socket.assigns.plan && Conversion.create(scope, release.id, socket.assigns.plan) do
      {:ok, run} ->
        {:noreply,
         socket
         |> put_flash(:info, "Converting #{release.title}.")
         |> push_navigate(to: ~p"/conversions/#{run.id}")}

      _ ->
        {:noreply, put_flash(socket, :error, "There's nothing to convert.")}
    end
  end

  defp preview(%{assigns: %{root_id: nil}} = socket),
    do: assign(socket, plan: nil, error: "There's no Storage Root to put Copies in.")

  defp preview(socket) do
    %{current_scope: scope, release: release, root_id: root_id, format: format} = socket.assigns

    case Conversion.plan(scope, release.id, root_id, format) do
      {:ok, plan} ->
        assign(socket, plan: plan, error: nil)

      {:error, :no_ffmpeg} ->
        assign(socket,
          plan: nil,
          error: "There's no ffmpeg to convert with; see Conversion settings."
        )

      {:error, message} when is_binary(message) ->
        assign(socket, plan: nil, error: message)

      {:error, _} ->
        assign(socket, plan: nil, error: "That can't be converted.")
    end
  end

  defp action_label(:convert, format), do: "Convert to #{Conversion.format_name(format)}"
  defp action_label(:copy, _format), do: "Copy as it is"

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket}>
      <.link
        navigate={~p"/releases/#{@release.id}"}
        class="text-sm text-base-content/70 hover:underline"
      >
        ← {@release.title}
      </.link>
      <.header>
        Convert
        <:subtitle>
          Makes Copies of the files in another format, in a Storage Root of your choosing, named by
          its Naming Pattern. The originals aren't touched, and nothing is overwritten.
        </:subtitle>
      </.header>

      <.form for={%{}} id="convert-form" phx-change="change" class="flex flex-wrap items-center gap-3">
        <label class="flex items-center gap-2 text-sm">
          Into
          <select name="root" id="convert-root" class="select select-sm">
            <option :for={root <- @roots} value={root.id} selected={root.id == @root_id}>
              {root.name}
            </option>
          </select>
        </label>
        <label class="flex items-center gap-2 text-sm">
          as
          <select name="format" id="convert-format" class="select select-sm">
            <option :for={f <- Conversion.formats()} value={f} selected={f == @format}>
              {Conversion.format_name(f)}
            </option>
          </select>
        </label>
        <span :if={@plan && @plan.encoder} id="convert-encoder" class="text-sm text-base-content/60">
          with {Conversion.encoder_name(@plan.encoder)}
        </span>
      </.form>

      <p :if={@error} id="convert-error" class="mt-4 text-sm text-error">
        <.icon name="hero-exclamation-circle" class="size-4" /> {@error}
      </p>

      <div :if={@plan} class="mt-6 space-y-4">
        <p id="convert-size" class="text-sm">
          About {Format.size(@plan.bytes)}
          <span :if={@plan.free}>
            of {Format.size(@plan.free)} free on {@plan.root.name}
          </span>
          <span :if={@plan.free && @plan.bytes > @plan.free} class="font-medium text-error">
            — that's more than there is.
          </span>
        </p>

        <ul
          :if={@plan.notices != []}
          id="convert-notices"
          class="space-y-1 text-sm text-base-content/70"
        >
          <li :for={notice <- @plan.notices}>
            <.icon name="hero-information-circle" class="size-4" /> {notice}
          </li>
        </ul>
        <p :if={@plan.not_carried != []} id="convert-not-carried" class="text-sm text-base-content/70">
          <.icon name="hero-information-circle" class="size-4" />
          Not carried to the Copies: {Enum.join(@plan.not_carried, ", ")}
        </p>

        <table :if={@plan.files != []} id="convert-files" class="table table-sm">
          <thead>
            <tr>
              <th>From</th>
              <th>To</th>
              <th></th>
            </tr>
          </thead>
          <tbody>
            <tr
              :for={entry <- @plan.files}
              id={"convert-file-#{entry.file.id}"}
              data-action={entry.action}
            >
              <td class="font-mono text-xs">{entry.from}</td>
              <td class="font-mono text-xs">{entry.to}</td>
              <td class="text-xs">{action_label(entry.action, @plan.format)}</td>
            </tr>
          </tbody>
        </table>

        <div :if={@plan.skipped != []} id="convert-skipped">
          <h3 class="mb-1 text-sm font-medium">Skipped</h3>
          <ul class="space-y-1 text-sm">
            <li :for={entry <- @plan.skipped} id={"convert-skipped-#{entry.file.id}"}>
              <span class="font-mono text-xs">{entry.from}</span>
              <span class="text-base-content/60">— {entry.reason}</span>
            </li>
          </ul>
        </div>

        <button
          :if={@plan.files != []}
          id="convert-go"
          phx-click="convert"
          class="btn btn-primary"
        >
          {ngettext("Convert 1 file", "Convert %{count} files", length(@plan.files))}
        </button>
        <p :if={@plan.files == []} id="convert-nothing" class="text-sm text-base-content/60">
          Nothing to convert.
        </p>
      </div>
    </Layouts.app>
    """
  end
end
