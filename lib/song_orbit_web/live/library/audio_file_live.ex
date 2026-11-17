defmodule SongOrbitWeb.Library.AudioFileLive do
  use SongOrbitWeb, :live_view

  alias SongOrbit.{Authorization, Catalogue, Library, Repo, TagSnapshots}
  alias SongOrbitWeb.Format
  import SongOrbitWeb.TaggingComponents

  on_mount {SongOrbitWeb.UserAuth, {:require, :view_library}}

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

  defp load(socket, file) do
    {:ok, versions} = Library.list_versions(socket.assigns.current_scope, file)

    socket
    |> assign(:file, file)
    |> assign(:moved_from, Library.moved_from_candidates(file))
    |> assign(:unwritten, SongOrbit.Tagging.unwritten(audio_file_id: file.id))
    |> assign(:baseline, TagSnapshots.get_baseline(file))
    |> assign(:versions, versions)
    |> assign(:track, Catalogue.track_for(file))
    |> assign(:copy_of, SongOrbit.Conversion.Upkeep.copy_of(file.id))
    |> assign_rip(SongOrbit.RipLogs.verification(file.id))
  end

  defp assign_rip(socket, rip),
    do: assign(socket, rip: rip, rip_accuracy: rip && SongOrbit.RipLogs.file_accuracy(rip))

  defp copy_state(:tags), do: "Out of date: its original's tags or cover changed since."
  defp copy_state(:audio), do: "Out of date: its original's audio changed since."
  defp copy_state(:settings), do: "Made with quality settings that have changed since."

  defp copy_state(:original_gone),
    do: "Its original is missing or deleted, so it's left exactly as it is."

  defp copy_state(:current), do: "Up to date."

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket}>
      <.link navigate={~p"/library/files"} class="text-sm text-base-content/70 hover:underline">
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

      <div :if={@copy_of} id="file-copy-of" class="mb-4 text-sm">
        <.icon name="hero-arrow-path-rounded-square" class="size-4 align-text-bottom" />
        A Copy SongOrbit {if @copy_of.record.action == :copy,
          do: "copied",
          else: "converted to #{SongOrbit.Conversion.format_name(@copy_of.record.conversion.format)}"}
        <span :if={@copy_of.record.done_at}>on {Format.datetime(@copy_of.record.done_at)}</span>
        <span :if={@copy_of.original && is_nil(@copy_of.original.missing_since)}>
          from <.link navigate={~p"/library/files/#{@copy_of.original.id}"} class="link">
            {@copy_of.original.relative_path}
          </.link>.
        </span>
        <span id="file-copy-state" data-state={@copy_of.state}>{copy_state(@copy_of.state)}</span>
        <.link
          :if={@copy_of.state in [:tags, :audio, :settings]}
          navigate={~p"/conversions/copies"}
          class="link"
        >
          See Copies
        </.link>
      </div>

      <p
        :if={@rip}
        id="file-rip"
        data-verdict={@rip.verdict}
        class={["mb-4 text-sm", @rip.verdict == :mismatch && "text-error"]}
      >
        <.icon name="hero-check-badge" class="size-4 align-text-bottom" />
        {SongOrbitWeb.RipComponents.verdict_label(@rip)}<span :if={@rip.rip_log}>
          ({@rip.rip_log.ripper}, {Path.basename(@rip.rip_log.path)})</span>.
        Checked {Format.datetime(@rip.checked_at)}.
        <span :if={@rip.verdict == :mismatch}>
          Its audio has changed since it was ripped: bit rot, a bad copy, or an edit.
        </span>
        <span :if={@rip_accuracy} id="file-rip-accuracy" data-accuracy={@rip_accuracy.verdict}>
          Other rips: {SongOrbitWeb.RipComponents.accuracy_label(@rip_accuracy)}.
        </span>
      </p>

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
        <p class="mb-3 text-base-content/70">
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
              <p class="text-xs text-base-content/60">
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
      <p :if={is_nil(@file.inspected_at)} id="not-inspected" class="text-sm text-base-content/70">
        Details haven't been read yet. They're read after each Scan.
      </p>

      <section id="technical" class="rounded-lg border border-base-300 p-4">
        <h2 class="mb-3 font-semibold">Technical</h2>
        <dl class="grid grid-cols-2 gap-x-6 gap-y-2 text-sm sm:grid-cols-4">
          <.fact label="Format">{format(@file)}</.fact>
          <.fact label="Duration">{Format.duration(@file.duration_ms)}</.fact>
          <.fact label="Bitrate">{@file.bitrate && "#{round(@file.bitrate / 1000)} kbps"}</.fact>
          <.fact label="Sample rate">{@file.sample_rate && "#{@file.sample_rate / 1000} kHz"}</.fact>
          <.fact label="Bit depth">{@file.bit_depth && "#{@file.bit_depth}-bit"}</.fact>
          <.fact label="Channels">{channels(@file.channels)}</.fact>
          <.fact label="Size">{Format.size(@file.size)}</.fact>
          <.fact label="Modified">{Format.datetime(@file.mtime)}</.fact>
        </dl>
      </section>

      <section id="snapshots" class="rounded-lg border border-base-300 p-4">
        <h2 class="mb-3 font-semibold">Tag Snapshots</h2>
        <div :if={@baseline} id="baseline" class="text-sm">
          <p>
            <.icon name="hero-shield-check" class="size-4 text-success" />
            Baseline taken {Format.datetime(@baseline.inserted_at)}. The file as SongOrbit first found
            it can be restored byte for byte.
          </p>
          <dl class="mt-3 grid grid-cols-1 gap-x-6 gap-y-2 sm:grid-cols-3">
            <.fact label="Snapshot size">{Format.size(@baseline.skeleton_size)}</.fact>
            <.fact label="Audio Payload hash">
              <span class="font-mono text-xs">{short_hash(@baseline.audio_hash)}</span>
            </.fact>
            <.fact label="Audio since then">
              {if @file.audio_hash == @baseline.audio_hash, do: "Unchanged", else: "Changed"}
            </.fact>
          </dl>
        </div>
        <p :if={!@baseline && @file.snapshot_error} id="no-snapshot" class="text-sm text-warning">
          No Tag Snapshot: {@file.snapshot_error}. SongOrbit won't change this file's tags.
        </p>
        <p
          :if={!@baseline && !@file.snapshot_error}
          id="snapshot-pending"
          class="text-sm text-base-content/70"
        >
          Not taken yet. It's taken when the file's details are read.
        </p>
      </section>

      <section id="tags" class="rounded-lg border border-base-300 p-4">
        <h2 class="mb-3 font-semibold">
          Tags
          <span :if={@file.tag_format} class="ml-1 text-sm font-normal text-base-content/60">
            {@file.tag_format}
          </span>
        </h2>
        <p :if={@file.tags == %{}} class="text-sm text-base-content/70">No tags.</p>
        <table :if={@file.tags != %{}} class="w-full text-sm">
          <tbody class="divide-y divide-base-200">
            <tr :for={{key, values} <- Enum.sort_by(@file.tags, &String.downcase(elem(&1, 0)))}>
              <th class="w-1/3 py-1.5 pr-4 text-left align-top font-mono text-xs font-normal text-base-content/70">
                {key}
              </th>
              <td class="py-1.5 break-words">
                <div :for={value <- values}>{value}</div>
              </td>
            </tr>
          </tbody>
        </table>
      </section>

      <section id="history" class="rounded-lg border border-base-300 p-4">
        <h2 class="mb-3 font-semibold">History</h2>
        <p :if={@versions == []} class="text-sm text-base-content/70">
          Nothing recorded yet. History starts when the file's details are first read.
        </p>
        <ol class="space-y-3 text-sm">
          <li
            :for={version <- @versions}
            id={"version-#{version.id}"}
            data-kind={version.kind}
            class="flex gap-3"
          >
            <.icon
              name={version_icon(version.kind)}
              class="mt-0.5 size-4 shrink-0 text-base-content/60"
            />
            <div class="min-w-0">
              <p>{version_text(version)}</p>
              <p class="text-xs text-base-content/60">
                {Format.datetime(version.inserted_at)}
                <span :if={version.tag_snapshot_id}>· Tag Snapshot kept</span>
                <.link
                  :if={version.details["tag_change_id"]}
                  navigate={~p"/tags/changes/#{version.details["tag_change_id"]}"}
                  class="link"
                >
                  · See the change
                </.link>
              </p>
            </div>
          </li>
        </ol>
      </section>

      <section :if={@file.pictures != []} id="pictures" class="rounded-lg border border-base-300 p-4">
        <h2 class="mb-3 font-semibold">Embedded pictures</h2>
        <ul class="space-y-1 text-sm">
          <li :for={picture <- @file.pictures}>
            {picture["type"]} · {picture["mime"]} · {Format.size(picture["size"])}
            <span :if={picture["width"]}>· {picture["width"]}×{picture["height"]}</span>
            <span :if={picture["description"] not in [nil, ""]} class="text-base-content/60">
              · {picture["description"]}
            </span>
          </li>
        </ul>
      </section>
    </Layouts.app>
    """
  end

  attr :label, :string, required: true
  slot :inner_block, required: true

  defp fact(assigns) do
    ~H"""
    <div>
      <dt class="text-xs text-base-content/60">{@label}</dt>
      <dd class="tabular-nums">{render_slot(@inner_block) || "—"}</dd>
    </div>
    """
  end

  defp format(%{codec: nil} = file), do: file.format |> to_string() |> String.upcase()
  defp format(file), do: "#{file.format |> to_string() |> String.upcase()} (#{file.codec})"

  defp channels(nil), do: nil
  defp channels(1), do: "Mono"
  defp channels(2), do: "Stereo"
  defp channels(n), do: "#{n} channels"

  defp track_position(%{track_number: nil}), do: "A track"
  defp track_position(%{disc_number: 1, track_number: n}), do: "Track #{n}"
  defp track_position(%{disc_number: d, track_number: n}), do: "Disc #{d}, track #{n}"

  defp version_icon(:first_seen), do: "hero-sparkles"
  defp version_icon(:moved), do: "hero-arrow-right-circle"
  defp version_icon(:tags_changed), do: "hero-tag"
  defp version_icon(:audio_changed), do: "hero-arrows-right-left"
  defp version_icon(:audio_reviewed), do: "hero-check-circle"
  defp version_icon(:missing), do: "hero-question-mark-circle"
  defp version_icon(:found), do: "hero-magnifying-glass-circle"
  defp version_icon(:tags_written), do: "hero-pencil-square"
  defp version_icon(:renamed), do: "hero-folder-arrow-down"

  defp version_text(%{kind: :first_seen}), do: "First read. Baseline Tag Snapshot taken."
  defp version_text(%{kind: :moved} = v), do: "Moved from #{v.details["from"]}"
  defp version_text(%{kind: :tags_changed}), do: "Tags changed outside SongOrbit"
  defp version_text(%{kind: :audio_changed}), do: "Audio changed. Needs review."

  defp version_text(%{kind: :audio_reviewed} = v),
    do: "Audio change accepted by #{v.details["by"]}"

  defp version_text(%{kind: :missing, details: %{"reason" => "storage_root_removed"}}),
    do: "Its Storage Root was removed. History kept."

  defp version_text(%{kind: :missing}), do: "A Scan couldn't find it"
  defp version_text(%{kind: :found}), do: "Found again"
  defp version_text(%{kind: :tags_written}), do: "Tags written by SongOrbit"
  defp version_text(%{kind: :renamed} = v), do: "Renamed by SongOrbit from #{v.details["from"]}"

  defp short_hash(hash), do: hash |> Base.encode16(case: :lower) |> binary_part(0, 16)
end
