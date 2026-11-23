defmodule CantellaWeb.Catalogue.ReleaseConvertLive do
  @moduledoc """
  Converting Releases (#37): one from its page, or several, such as every
  Release of an Artist or a selection from Releases. The Editor picks a
  Storage Root and a format, previews each Copy (converted, copied as it
  is, or skipped and why) against the root's free space, then converts
  them all together.
  """
  use CantellaWeb, :live_view

  alias Cantella.{Catalogue, Conversion, Library}
  alias CantellaWeb.Format

  on_mount {CantellaWeb.UserAuth, {:require, :edit_library}}

  @impl true
  def mount(params, _session, socket) do
    scope = socket.assigns.current_scope

    ids =
      case params do
        %{"id" => id} -> [id]
        %{"ids" => ids} -> ids |> String.split(",", trim: true) |> Enum.uniq()
        _ -> []
      end

    releases =
      for id <- ids, {:ok, release} <- [Catalogue.get_release(scope, id)], do: release

    case releases do
      [] ->
        {:ok,
         socket
         |> put_flash(:error, "Those Releases aren't in the catalogue.")
         |> push_navigate(to: ~p"/releases")}

      releases ->
        {:ok, roots} = Library.list_storage_roots(scope)

        {:ok,
         socket
         |> assign(:page_title, title(releases))
         |> assign(:releases, releases)
         |> assign(:roots, roots)
         |> assign(:root_id, default_root(roots, releases))
         |> assign(:format, "aac")
         |> preview()}
    end
  end

  defp title([release]), do: "Convert #{release.title}"
  defp title(releases), do: "Convert #{length(releases)} Releases"

  # The first Storage Root holding none of the Releases' files.
  defp default_root(roots, releases) do
    used =
      for r <- releases,
          t <- r.tracks,
          f <- t.audio_files,
          into: MapSet.new(),
          do: f.storage_root_id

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
    # Planned afresh, so it reflects the disk as it is now.
    socket = preview(socket)
    plans = socket.assigns.plans

    case plans && Conversion.create_many(socket.assigns.current_scope, plans) do
      {:ok, batch_id} ->
        {:noreply,
         socket
         |> put_flash(:info, "Converting.")
         |> push_navigate(to: ~p"/conversions/#{batch_id}")}

      _ ->
        {:noreply, put_flash(socket, :error, "There's nothing to convert.")}
    end
  end

  defp preview(%{assigns: %{root_id: nil}} = socket),
    do: assign(socket, plans: nil, error: :needs_own_root)

  # Copies never go beside their originals, so one root can't take them.
  defp preview(%{assigns: %{roots: [_only]}} = socket),
    do: assign(socket, plans: nil, error: :needs_own_root)

  defp preview(socket) do
    %{current_scope: scope, releases: releases, root_id: root_id, format: format} =
      socket.assigns

    case Conversion.plan_many(scope, Enum.map(releases, & &1.id), root_id, format) do
      {:ok, plans} ->
        assign(socket, plans: plans, error: nil)

      {:error, :no_ffmpeg} ->
        assign(socket,
          plans: nil,
          error: "There's no ffmpeg to convert with; see Conversion settings."
        )

      {:error, message} when is_binary(message) ->
        assign(socket, plans: nil, error: message)

      {:error, _} ->
        assign(socket, plans: nil, error: "That can't be converted.")
    end
  end

  defp action_label(:convert, format), do: "Convert to #{Conversion.format_name(format)}"
  defp action_label(:copy, _format), do: "Copy as it is"

  defp totals(plans) do
    files = Enum.flat_map(plans, & &1.plan.files)
    first = List.first(plans)

    %{
      files: length(files),
      bytes: files |> Enum.map(& &1.bytes) |> Enum.sum(),
      free: first && first.plan.free,
      root: first && first.plan.root,
      encoder: first && first.plan.encoder,
      notices: plans |> Enum.flat_map(& &1.plan.notices) |> Enum.uniq(),
      not_carried: plans |> Enum.flat_map(& &1.plan.not_carried) |> Enum.uniq() |> Enum.sort()
    }
  end

  @impl true
  def render(assigns) do
    assigns = assign(assigns, :totals, assigns.plans && totals(assigns.plans))

    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
      <.link
        :if={match?([_], @releases)}
        navigate={~p"/releases/#{hd(@releases).id}"}
        class="text-sm text-subtle hover:underline"
      >
        ← {hd(@releases).title}
      </.link>
      <.header>
        {if match?([_], @releases), do: "Convert", else: "Convert #{length(@releases)} Releases"}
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
        <span
          :if={@totals && @totals.encoder}
          id="convert-encoder"
          class="text-sm text-muted"
        >
          with {Conversion.encoder_name(@totals.encoder)}
        </span>
      </.form>

      <p :if={@error == :needs_own_root} id="convert-error" class="mt-4 text-sm text-error">
        <.icon name="hero-exclamation-circle" class="size-4" />
        Copies go in a Storage Root of their own, such as one for your phone, never beside their
        originals.
        <.link navigate={~p"/settings/storage-roots"} class="link">Add a Storage Root</.link>
        to convert into.
      </p>
      <p :if={is_binary(@error)} id="convert-error" class="mt-4 text-sm text-error">
        <.icon name="hero-exclamation-circle" class="size-4" /> {@error}
      </p>

      <div :if={@totals} class="mt-6 space-y-4">
        <p id="convert-size" class="text-sm">
          About {Format.size(@totals.bytes)}
          <span :if={@totals.free}>
            of {Format.size(@totals.free)} free on {@totals.root.name}
          </span>
          <span :if={@totals.free && @totals.bytes > @totals.free} class="font-medium text-error">
            — that's more than there is.
          </span>
        </p>

        <ul
          :if={@totals.notices != []}
          id="convert-notices"
          class="space-y-1 text-sm text-subtle"
        >
          <li :for={notice <- @totals.notices}>
            <.icon name="hero-information-circle" class="size-4" /> {notice}
          </li>
        </ul>
        <p
          :if={@totals.not_carried != []}
          id="convert-not-carried"
          class="text-sm text-subtle"
        >
          <.icon name="hero-information-circle" class="size-4" />
          Not carried to the Copies: {Enum.join(@totals.not_carried, ", ")}
        </p>

        <section
          :for={%{release: release, plan: plan} <- @plans}
          id={"convert-release-#{release.id}"}
          class="space-y-2"
        >
          <h3 :if={length(@plans) > 1} class="font-medium">
            {release.title}
            <span class="text-sm font-normal text-muted">
              · {ngettext("1 file", "%{count} files", length(plan.files))}
              <span :if={plan.skipped != []}>, {length(plan.skipped)} skipped</span>
            </span>
          </h3>

          <table :if={plan.files != []} class="convert-files table table-sm">
            <thead>
              <tr>
                <th>From</th>
                <th>To</th>
                <th></th>
              </tr>
            </thead>
            <tbody>
              <tr
                :for={entry <- plan.files}
                id={"convert-file-#{entry.file.id}"}
                data-action={entry.action}
              >
                <td class="font-mono text-xs">{entry.from}</td>
                <td class="font-mono text-xs">{entry.to}</td>
                <td class="text-xs">{action_label(entry.action, plan.format)}</td>
              </tr>
            </tbody>
          </table>

          <ul :if={plan.skipped != []} class="convert-skipped space-y-1 text-sm">
            <li :for={entry <- plan.skipped} id={"convert-skipped-#{entry.file.id}"}>
              <span class="font-mono text-xs">{entry.from}</span>
              <span class="text-muted">— {entry.reason}</span>
            </li>
          </ul>
        </section>

        <button :if={@totals.files > 0} id="convert-go" phx-click="convert" class="btn btn-primary">
          {ngettext("Convert 1 file", "Convert %{count} files", @totals.files)}
        </button>
        <p :if={@totals.files == 0} id="convert-nothing" class="text-sm text-muted">
          Nothing to convert.
        </p>
      </div>
    </Layouts.app>
    """
  end
end
