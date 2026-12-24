defmodule CantellaWeb.Library.ImportLive do
  @moduledoc """
  Bring files into the library by dropping them on the page. Each goes to
  the Storage Root that holds its kind, in an Incoming folder, and is then
  scanned and catalogued. Nothing is renamed or filed here: the usual rename
  and move step does that, with its preview.
  """
  use CantellaWeb, :live_view

  alias Cantella.Acquisition.Import
  alias Cantella.Library.Intake

  on_mount {CantellaWeb.UserAuth, {:require, :edit_library}}

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "Import files")
     |> assign(:result, nil)
     |> assign(:turned_away, [])
     |> assign_roots()
     |> allow_upload(:files,
       # Which names are audio is checked in `validate`: the MIME table here
       # doesn't know every extension (flac, m4a, wv).
       accept: :any,
       max_entries: 500,
       max_file_size: 4_000_000_000,
       auto_upload: false
     )}
  end

  defp assign_roots(socket),
    do:
      assign(socket,
        roots: %{"lossless" => Import.root("lossless"), "lossy" => Import.root("lossy")}
      )

  @impl true
  def handle_event("validate", _params, socket) do
    {audio, other} =
      Enum.split_with(socket.assigns.uploads.files.entries, &Intake.audio?(&1.client_name))

    socket = Enum.reduce(other, socket, &cancel_upload(&2, :files, &1.ref))
    turned_away = Enum.uniq(socket.assigns.turned_away ++ Enum.map(other, & &1.client_name))
    _ = audio
    {:noreply, assign(socket, :turned_away, turned_away)}
  end

  def handle_event("cancel", %{"ref" => ref}, socket),
    do: {:noreply, cancel_upload(socket, :files, ref)}

  def handle_event("import", _params, socket) do
    socket = assign(socket, :turned_away, [])
    scope = socket.assigns.current_scope

    results =
      consume_uploaded_entries(socket, :files, fn %{path: path}, entry ->
        {:ok, {entry.client_name, Intake.keep(scope, path, entry.client_name)}}
      end)

    kept = for {_name, {:ok, kept}} <- results, do: kept
    failed = for {name, {:error, why}} <- results, do: {name, why}
    Intake.scan(Enum.map(kept, & &1.root))

    {:noreply,
     assign(socket, :result, %{
       kept: Enum.frequencies_by(kept, &{&1.root.name, &1.kind}),
       failed: failed
     })}
  end

  defp error_text(:too_large), do: "is too large"
  defp error_text(:not_accepted), do: "isn't an audio file Cantella manages"
  defp error_text(:too_many_files), do: "— too many files at once"
  defp error_text(other), do: to_string(other)

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
      <.header eyebrow="Organisation" icon="hero-arrow-up-tray">
        Import files
        <:subtitle>
          Drop audio files here. Lossless files go to the Storage Root that holds lossless, lossy
          files to the one that holds lossy, each into an "Incoming" folder. Cantella then scans
          and catalogues them. Nothing is renamed or filed for you: do that from the usual rename
          step, with its preview.
        </:subtitle>
      </.header>

      <section id="import-roots" class="panel space-y-1 text-sm">
        <p :for={kind <- ["lossless", "lossy"]} id={"import-root-#{kind}"}>
          <span class="font-medium">{String.capitalize(kind)}:</span>
          <span :if={@roots[kind]}>{@roots[kind].name}</span>
          <span :if={!@roots[kind]} class="text-error">
            no Storage Root takes it. Set one up in Settings → Storage Roots.
          </span>
        </p>
      </section>

      <form id="import-form" phx-change="validate" phx-submit="import" class="space-y-3">
        <div
          id="import-drop"
          phx-drop-target={@uploads.files.ref}
          class="flex min-h-40 flex-col items-center justify-center gap-2 rounded-2xl border-2 border-dashed border-base-300 bg-base-200/40 p-6 text-center"
        >
          <.icon name="hero-arrow-up-tray" class="size-8 text-muted" />
          <p>Drop files here, or</p>
          <.live_file_input upload={@uploads.files} class="file-input file-input-sm" />
          <p class="text-xs text-muted">
            FLAC, MP3, M4A, Ogg, Opus, WAV, AIFF and WavPack. Folders can't be dropped: pick their files.
          </p>
        </div>

        <p :if={@turned_away != []} id="import-turned-away" class="text-sm text-error">
          Not audio files Cantella manages, so left out: {Enum.join(@turned_away, ", ")}
        </p>

        <p :for={err <- upload_errors(@uploads.files)} class="text-sm text-error">
          {error_text(err)}
        </p>

        <ul :if={@uploads.files.entries != []} id="import-entries" class="space-y-1 text-sm">
          <li
            :for={entry <- @uploads.files.entries}
            id={"import-#{entry.ref}"}
            class="flex items-center gap-3"
          >
            <span class="min-w-0 flex-1 truncate">{entry.client_name}</span>
            <progress class="progress w-32" value={entry.progress} max="100">
              {entry.progress}%
            </progress>
            <span :for={err <- upload_errors(@uploads.files, entry)} class="text-error">
              {error_text(err)}
            </span>
            <button
              type="button"
              phx-click="cancel"
              phx-value-ref={entry.ref}
              class="btn btn-xs btn-ghost"
            >
              Remove
            </button>
          </li>
        </ul>

        <button
          :if={@uploads.files.entries != []}
          id="import-go"
          class="btn btn-primary"
          disabled={Enum.any?(@uploads.files.entries, &(upload_errors(@uploads.files, &1) != []))}
        >
          Import {length(@uploads.files.entries)} {ngettext(
            "file",
            "files",
            length(@uploads.files.entries)
          )}
        </button>
      </form>

      <section :if={@result} id="import-result" class="panel space-y-2">
        <p :for={{{root, kind}, count} <- @result.kept} class="text-sm">
          {ngettext("1 file", "%{count} files", count)} ({kind}) kept in {root}'s Incoming folder.
          Cantella is scanning it now.
        </p>
        <p :if={@result.kept == %{} and @result.failed == []} class="text-sm">Nothing to import.</p>
        <ul :if={@result.failed != []} id="import-failed" class="list-disc pl-5 text-sm text-error">
          <li :for={{name, why} <- @result.failed}>{name}: {why}</li>
        </ul>
        <.link navigate={~p"/library/files"} class="link text-sm">See your files</.link>
      </section>
    </Layouts.app>
    """
  end
end
