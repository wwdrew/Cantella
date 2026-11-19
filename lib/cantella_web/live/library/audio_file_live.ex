defmodule CantellaWeb.Library.AudioFileLive do
  use CantellaWeb, :live_view

  alias Cantella.{Authorization, Library, Repo, TagSnapshots}
  alias Cantella.Library.FileType
  alias Cantella.Tagging.Locks
  alias CantellaWeb.Format
  import CantellaWeb.TaggingComponents
  import CantellaWeb.ProvenanceComponents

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

  defp acoustid_text(nil), do: "Not fingerprinted yet"

  defp acoustid_text(%{error: error}) when is_binary(error),
    do: "Couldn't be fingerprinted: #{error}"

  defp acoustid_text(%{looked_up_at: nil}), do: "Fingerprinted; not looked up yet"

  defp acoustid_text(%{outcome: :identified, score: score}),
    do: "Identified (score #{Float.round(score * 100) |> trunc()}%)"

  defp acoustid_text(%{outcome: :doubtful, score: score}) when is_float(score),
    do: "Not sure (best score #{Float.round(score * 100) |> trunc()}%)"

  defp acoustid_text(%{outcome: :doubtful}), do: "Not sure"
  defp acoustid_text(%{outcome: :unknown}), do: "Not known to AcoustID"
  defp acoustid_text(_), do: "Fingerprinted"

  # What a log gave beside what the file has now.
  defp comparison(nil, _now), do: "—"
  defp comparison(same, same), do: "#{same} ✓"
  defp comparison(expected, now), do: "#{expected} ≠ #{now}"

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

      <ul
        :if={@facts.attention != []}
        id="file-attention"
        class="alert alert-error flex-col items-start gap-1 text-sm"
      >
        <li :for={{text, path} <- @facts.attention}>
          <.icon name="hero-exclamation-circle" class="size-4" /> {text}
          <.link navigate={path} class="link">Sort it out</.link>
        </li>
      </ul>

      <nav
        :if={@facts.other_files != []}
        id="file-switcher"
        class="flex flex-wrap items-center gap-2 text-sm"
        aria-label="This Track's files"
      >
        <span class="text-base-content/60">This Track's files:</span>
        <span class="badge badge-sm badge-primary">
          {Format.file_type(FileType.of(@file))} · this one
        </span>
        <.link
          :for={other <- @facts.other_files}
          navigate={~p"/library/files/#{other.id}"}
          class="badge badge-sm badge-ghost hover:underline"
          title={"#{other.storage_root.name}: #{other.relative_path}"}
        >
          {Format.file_type(FileType.of(other))}
        </.link>
      </nav>

      <section id="identity" class="rounded-lg border border-base-300 p-4">
        <h2 class="mb-3 font-semibold">Identity</h2>
        <dl class="grid grid-cols-1 gap-x-6 gap-y-3 text-sm sm:grid-cols-2">
          <.fact label="Track">
            <span :if={@track} id="identity-track">
              {track_position(@track)}, {@track.title}, on
              <.link navigate={~p"/releases/#{@track.release.id}"} class="link">
                {@track.release.title}
              </.link>
              <span :if={@track.release.artist}>
                by
                <.link navigate={~p"/artists/#{@track.release.artist.id}"} class="link">
                  {@track.release.artist.name}
                </.link>
              </span>
            </span>
            <span :if={!@track} class="text-base-content/60">Not catalogued yet</span>
          </.fact>
          <.fact label="Recording">
            <span :if={@facts.recording} id="identity-recording">
              {@facts.recording.title}
              <a
                :if={@facts.recording.musicbrainz_id}
                href={"https://musicbrainz.org/recording/#{@facts.recording.musicbrainz_id}"}
                target="_blank"
                rel="noopener"
                class="link"
              >
                on MusicBrainz
              </a>
            </span>
          </.fact>
          <.fact label="AcoustID">
            <span
              id="identity-acoustid"
              data-outcome={@facts.fingerprint && @facts.fingerprint.outcome}
            >
              {acoustid_text(@facts.fingerprint)}
              <a
                :if={@facts.fingerprint && @facts.fingerprint.acoustid_id}
                href={"https://acoustid.org/track/#{@facts.fingerprint.acoustid_id}"}
                target="_blank"
                rel="noopener"
                class="link"
              >
                on AcoustID
              </a>
              <span :if={@facts.acoustid == :agrees} class="text-success">
                · the catalogue's Recording
              </span>
              <span :if={@facts.acoustid == :disagrees} class="font-medium text-error">
                · not the catalogue's Recording
              </span>
            </span>
          </.fact>
          <.fact label="ISRC"><span id="identity-isrc">{@facts.isrc}</span></.fact>
        </dl>
      </section>

      <section id="rip-section" class="rounded-lg border border-base-300 p-4">
        <h2 class="mb-3 font-semibold">Rip</h2>
        <p
          :if={@rip}
          id="file-rip"
          data-verdict={@rip.verdict}
          class={["text-sm", @rip.verdict == :mismatch && "text-error"]}
        >
          <.icon name="hero-check-badge" class="size-4 align-text-bottom" />
          {CantellaWeb.RipComponents.verdict_label(@rip)}<span :if={@rip.rip_log}>
              ({@rip.rip_log.ripper}, {Path.basename(@rip.rip_log.path)})</span>.
          Checked {Format.datetime(@rip.checked_at)}.
          <span :if={@rip.verdict == :mismatch}>
            Its audio has changed since it was ripped: bit rot, a bad copy, or an edit.
          </span>
          <span :if={@rip_accuracy} id="file-rip-accuracy" data-accuracy={@rip_accuracy.verdict}>
            Other rips: {CantellaWeb.RipComponents.accuracy_label(@rip_accuracy)}.
          </span>
        </p>
        <p :if={!@rip} id="file-no-rip" class="text-sm text-base-content/60">
          {if FileType.lossless?(@file.format, @file.codec),
            do: "No rip log describes this file.",
            else: "A lossy file can't be checked against a rip log."}
        </p>
        <table :if={@rip && @rip.comparisons != []} class="table table-xs mt-2">
          <thead>
            <tr>
              <th>Log</th>
              <th>CRC32</th>
              <th>AccurateRip v1</th>
              <th>AccurateRip v2</th>
            </tr>
          </thead>
          <tbody>
            <tr
              :for={c <- @rip.comparisons}
              class="rip-comparison"
              data-matches={to_string(c["matches"])}
            >
              <td class="font-mono">{Path.basename(c["path"])}</td>
              <td :for={key <- ~w(crc ar_v1 ar_v2)} class="font-mono">
                {comparison(c["expected"][key], @rip.computed[key])}
              </td>
            </tr>
          </tbody>
        </table>
      </section>

      <section
        :if={@copy_of || @facts.copies != []}
        id="copies-section"
        class="rounded-lg border border-base-300 p-4"
      >
        <h2 class="mb-3 font-semibold">Copies</h2>
        <div :if={@copy_of} id="file-copy-of" class="text-sm">
          <.icon name="hero-arrow-path-rounded-square" class="size-4 align-text-bottom" />
          A Copy Cantella {if @copy_of.record.action == :copy,
            do: "copied",
            else: "converted to #{Cantella.Conversion.format_name(@copy_of.record.conversion.format)}"}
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
        <ul :if={@facts.copies != []} id="file-copies" class="space-y-1 text-sm">
          <li :for={copy <- @facts.copies} data-state={copy.state}>
            <.link navigate={~p"/library/files/#{copy.copy.id}"} class="link font-mono text-xs">
              {copy.copy.storage_root.name}: {copy.copy.relative_path}
            </.link>
            <span class="text-base-content/60">· {copy_state(copy.state)}</span>
          </li>
        </ul>
      </section>

      <section :if={@track} id="web-databases" class="rounded-lg border border-base-300 p-4">
        <h2 class="mb-3 font-semibold">Its Release elsewhere</h2>
        <ul class="space-y-1 text-sm">
          <li id="web-musicbrainz">
            MusicBrainz:
            <a
              :if={@facts.musicbrainz}
              href={Cantella.MusicBrainz.url(@facts.musicbrainz)}
              target="_blank"
              rel="noopener"
              class="link"
            >
              {@facts.musicbrainz.name || "linked"}
            </a>
            <span :if={!@facts.musicbrainz} class="text-base-content/60">not linked</span>
          </li>
          <li id="web-discogs">
            Discogs:
            <a
              :if={@facts.discogs}
              href={Cantella.Discogs.url(@facts.discogs)}
              target="_blank"
              rel="noopener"
              class="link"
            >
              {@facts.discogs.name || "linked"}
            </a>
            <span :if={!@facts.discogs} class="text-base-content/60">not linked</span>
          </li>
          <li id="web-your-discogs">
            Your Discogs collection:
            <span :if={@facts.collection == []} class="text-base-content/60">not in it</span>
            <span :for={row <- @facts.collection}>
              {Cantella.Discogs.Collection.status_label(row.item, row.status)} ({Enum.join(
                Cantella.Discogs.Collection.media(row.item),
                ", "
              )})
            </span>
          </li>
        </ul>
      </section>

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
            Baseline taken {Format.datetime(@baseline.inserted_at)}. The file as Cantella first found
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
          No Tag Snapshot: {@file.snapshot_error}. Cantella won't change this file's tags.
        </p>
        <p
          :if={!@baseline && !@file.snapshot_error}
          id="snapshot-pending"
          class="text-sm text-base-content/70"
        >
          Not taken yet. It's taken when the file's details are read.
        </p>
      </section>

      <section :if={@value_rows != []} id="values" class="rounded-lg border border-base-300 p-4">
        <h2 class="mb-1 font-semibold">Track values</h2>
        <.values_table
          id="file-value"
          rows={@value_rows}
          release_id={@track && @track.release_id}
          track_id={@file.track_id}
          can_edit={Cantella.Authorization.can?(@current_scope, :edit_library)}
        />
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
  defp version_text(%{kind: :tags_changed}), do: "Tags changed outside Cantella"
  defp version_text(%{kind: :audio_changed}), do: "Audio changed. Needs review."

  defp version_text(%{kind: :audio_reviewed} = v),
    do: "Audio change accepted by #{v.details["by"]}"

  defp version_text(%{kind: :missing, details: %{"reason" => "storage_root_removed"}}),
    do: "Its Storage Root was removed. History kept."

  defp version_text(%{kind: :missing}), do: "A Scan couldn't find it"
  defp version_text(%{kind: :found}), do: "Found again"
  defp version_text(%{kind: :tags_written}), do: "Tags written by Cantella"
  defp version_text(%{kind: :renamed} = v), do: "Renamed by Cantella from #{v.details["from"]}"

  defp short_hash(hash), do: hash |> Base.encode16(case: :lower) |> binary_part(0, 16)
end
