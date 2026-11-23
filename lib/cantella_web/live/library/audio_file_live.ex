defmodule CantellaWeb.Library.AudioFileLive do
  use CantellaWeb, :live_view

  alias Cantella.{Authorization, Library, Repo, TagSnapshots}
  alias Cantella.Tagging.Locks
  alias CantellaWeb.Format
  import CantellaWeb.TaggingComponents
  import CantellaWeb.AudioFileComponents

  on_mount {CantellaWeb.UserAuth, {:require, :view_library}}

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    case Library.get_audio_file(socket.assigns.current_scope, id) do
      {:ok, file} ->
        {:ok, socket |> assign(:page_title, Path.basename(file.relative_path)) |> load(file)}

      {:error, _} ->
        {:ok,
         socket
         |> put_flash(:error, "That file isn't in the library.")
         |> push_navigate(to: ~p"/library/files")}
    end
  end

  @impl true
  def handle_event("lock-field", %{"field" => field}, socket),
    do:
      lock_event(socket, &Locks.lock_track(&1, socket.assigns.file.track_id, track_field(field)))

  def handle_event("unlock-field", %{"field" => field}, socket),
    do:
      lock_event(
        socket,
        &Locks.unlock_track(&1, socket.assigns.file.track_id, track_field(field))
      )

  def handle_event("keep-lock", %{"lock" => id}, socket),
    do: lock_event(socket, &Locks.keep_new(&1, id))

  def handle_event("accept-audio-change", _params, socket) do
    {:ok, file} = Library.accept_audio_change(socket.assigns.current_scope, socket.assigns.file)
    {:noreply, socket |> put_flash(:info, "Audio change accepted.") |> load(file)}
  end

  def handle_event(event, %{"ids" => ids}, socket)
      when event in ["write-unwritten", "discard-unwritten"] do
    message = handle_unwritten(event, ids, socket.assigns.current_scope)
    {:noreply, socket |> put_flash(:info, message) |> load(Repo.reload!(socket.assigns.file))}
  end

  def handle_event("join-move", %{"from" => old_id}, socket) do
    %{current_scope: scope, file: file, moved_from: candidates} = socket.assigns

    with %{} = old <- Enum.find(candidates, &(&1.id == old_id)),
         {:ok, old} <- Library.join_move(scope, file, old) do
      {:noreply,
       socket
       |> put_flash(:info, "Joined: this file keeps the history of #{old.relative_path}.")
       |> push_navigate(to: ~p"/library/files/#{old.id}")}
    else
      _ -> {:noreply, put_flash(socket, :error, "Couldn't join those files.")}
    end
  end

  defp track_field(name), do: Enum.find(Locks.track_fields(), &(to_string(&1) == name))

  defp lock_event(socket, fun) do
    case fun.(socket.assigns.current_scope) do
      :ok -> {:noreply, assign(socket, :value_rows, value_rows(socket.assigns.file))}
      _ -> {:noreply, put_flash(socket, :error, "That can't be locked.")}
    end
  end

  defp load(socket, file) do
    {:ok, versions} = Library.list_versions(socket.assigns.current_scope, file)

    socket
    |> assign(:file, file)
    |> assign(:moved_from, Library.moved_from_candidates(file))
    |> assign(:unwritten, Cantella.Tagging.unwritten(audio_file_id: file.id))
    |> assign(:baseline, TagSnapshots.get_baseline(file))
    |> assign(:versions, versions)
    |> assign(:value_rows, value_rows(file))
    |> assign_facts(file)
  end

  # The Track's own fields, where each came from, and its lock (#150).
  defp value_rows(%{track_id: nil}), do: []

  defp value_rows(file) do
    values = Cantella.Tagging.file_values(file)
    provenance = Cantella.Tagging.Provenance.for_files([file.id])[file.id] || %{}
    track = Repo.preload(Repo.get!(Cantella.Catalogue.Track, file.track_id), :audio_files)
    locks = Locks.for_release(track.release_id).tracks[track.id] || %{}

    for field <- Locks.track_fields() do
      lock = locks[field]
      now = Locks.track_value(track, field)

      %{
        field: field,
        value: Cantella.Tagging.shown(field, values[field]),
        mixed: false,
        entry: provenance[to_string(field)],
        lock: lock,
        changed: if(lock && lock.value != now, do: now)
      }
    end
  end

  defp assign_facts(socket, file) do
    facts = Cantella.FileFacts.for_file(socket.assigns.current_scope, file)

    assign(socket,
      facts: facts,
      track: facts.track,
      copy_of: facts.copy_of,
      rip: facts.rip,
      rip_accuracy: facts.rip_accuracy
    )
  end

  defp track_position(%{track_number: nil}), do: "A track"
  defp track_position(%{disc_number: 1, track_number: n}), do: "Track #{n}"
  defp track_position(%{disc_number: d, track_number: n}), do: "Disc #{d}, track #{n}"

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
      <.link navigate={~p"/library/files"} class="text-sm text-subtle hover:underline">
        ← Files
      </.link>
      <.header>
        {Path.basename(@file.relative_path)}
        <:subtitle>
          <span class="font-mono">{@file.relative_path}</span>
          in {@file.storage_root.name}
          <span :if={@track} id="catalogue-track" class="block">
            {track_position(@track)} on <span class="font-medium">{@track.release.title}</span>
            <span :if={@track.release.artist}>by {@track.release.artist.name}</span>
            <span :if={@track.release.year}>({@track.release.year})</span>
          </span>
        </:subtitle>
        <:actions :if={
          Authorization.can?(@current_scope, :edit_library) and is_nil(@file.missing_since)
        }>
          <.link
            navigate={~p"/library/files/#{@file.id}/revert"}
            id="revert-file"
            class="btn btn-sm btn-ghost"
          >
            <.icon name="hero-arrow-uturn-left" class="size-4" /> Revert tags…
          </.link>
        </:actions>
      </.header>

      <div :if={@file.missing_since} id="file-missing" class="alert alert-warning text-sm">
        A Scan couldn't find this file on {Format.datetime(@file.missing_since)}.
      </div>
      <div :if={@file.audio_changed_at} id="audio-changed" class="alert alert-warning text-sm">
        <span>
          A rescan on {Format.datetime(@file.audio_changed_at)} found different audio in this file.
          Its tags and history are kept, but check it's the recording you expect.
        </span>
        <button
          :if={Authorization.can?(@current_scope, :edit_library)}
          id="accept-audio-change"
          phx-click="accept-audio-change"
          class="btn btn-sm"
        >
          It's fine
        </button>
      </div>
      <.unwritten_changes
        id="unwritten"
        unwritten={@unwritten}
        can_edit={Authorization.can?(@current_scope, :edit_library)}
        show_file={false}
      />
      <section
        :if={@moved_from != []}
        id="possible-move"
        class="rounded-lg border border-warning/40 bg-warning/5 p-4 text-sm"
      >
        <h2 class="font-semibold">Was this file moved?</h2>
        <p class="mb-3 text-subtle">
          It has the same audio as {ngettext(
            "a missing file",
            "%{count} missing files",
            length(@moved_from)
          )}. If it's one of them moved, joining keeps that file's history, Tag Snapshots and catalogue place.
        </p>
        <ul class="divide-y divide-base-300">
          <li
            :for={old <- @moved_from}
            id={"moved-from-#{old.id}"}
            class="flex items-center gap-3 py-2"
          >
            <div class="min-w-0 flex-1">
              <p class="truncate font-mono">{old.relative_path}</p>
              <p class="text-xs text-muted">
                in {old.storage_root.name} · missing since {Format.datetime(old.missing_since)}
              </p>
            </div>
            <button
              :if={Authorization.can?(@current_scope, :edit_library)}
              id={"join-move-#{old.id}"}
              phx-click="join-move"
              phx-value-from={old.id}
              class="btn btn-sm"
            >
              It's this one
            </button>
          </li>
        </ul>
      </section>
      <div :if={@file.inspection_error} id="inspection-error" class="alert alert-error text-sm">
        Couldn't read everything: {@file.inspection_error}
      </div>
      <p :if={is_nil(@file.inspected_at)} id="not-inspected" class="text-sm text-subtle">
        Details haven't been read yet. They're read after each Scan.
      </p>

      <.file_detail
        file={@file}
        facts={@facts}
        baseline={@baseline}
        versions={@versions}
        value_rows={@value_rows}
        can_edit={Authorization.can?(@current_scope, :edit_library)}
      />
    </Layouts.app>
    """
  end
end
