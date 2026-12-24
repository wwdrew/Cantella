defmodule CantellaWeb.Catalogue.ReleaseLive do
  use CantellaWeb, :live_view

  import CantellaWeb.TaggingComponents
  import CantellaWeb.DiscogsComponents
  import CantellaWeb.SuggestionComponents
  import CantellaWeb.EditionComponents
  import CantellaWeb.MusicBrainzComponents
  import CantellaWeb.ArtworkComponents
  import CantellaWeb.UncataloguedComponents
  import CantellaWeb.RipComponents
  import CantellaWeb.ReplayGainComponents
  import CantellaWeb.ReleaseComponents

  alias Cantella.{
    Authorization,
    Catalogue,
    Discogs,
    Editions,
    Library,
    MusicBrainz,
    Renaming,
    TagSnapshots,
    Tagging
  }

  alias Cantella.Catalogue.{Grouping, ReleaseMerge, Uncatalogued}
  alias Cantella.Library.FileType
  alias Cantella.Tagging.{Locks, Move}
  alias CantellaWeb.Catalogue.ReleaseToFix

  @edition_fields [:label, :catalog_number, :barcode, :media, :country]
  alias CantellaWeb.Format

  on_mount {CantellaWeb.UserAuth, {:require, :view_library}}

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    case Catalogue.get_release(socket.assigns.current_scope, id) do
      {:ok, release} ->
        if connected?(socket) do
          Tagging.subscribe(release.id)
          Renaming.subscribe(release.id)
          Grouping.subscribe()
          Discogs.subscribe()
          MusicBrainz.subscribe()
          Cantella.AcoustID.subscribe()
          Cantella.Artwork.subscribe()
          Cantella.RipLogs.subscribe()
          Cantella.ReplayGain.subscribe()
        end

        {:ok,
         socket
         |> assign(:page_title, release.title)
         # `watched`: the Tag Change seen being written from this page, shown
         # where it was started (`written_at`).
         |> assign(tab: :tracks, previewing: nil, watched: nil, written_at: :top, fix: nil)
         |> load(release)
         |> assign(:issues, nil)
         |> assign(:accepted_missing, Cantella.Catalogue.MissingTracks.accepted(release.id))}

      {:error, _} ->
        {:ok,
         socket
         |> put_flash(:error, "That Release isn't in the catalogue.")
         |> push_navigate(to: ~p"/releases")}
    end
  end

  @tabs [
    tracks: "Tracks",
    editions: "Editions",
    metadata: "Metadata",
    sources: "Sources",
    files: "Files"
  ]

  @impl true
  def handle_params(params, _uri, socket) do
    tab = Enum.find(Keyword.keys(@tabs), :tracks, &(Atom.to_string(&1) == params["tab"]))

    # What to fix is looked for once the page is up.
    socket = if fix = params["fix"], do: assign(socket, :fix, fix), else: socket
    socket = socket |> assign(:tab, tab) |> assign(:panel, panel(params, socket))
    {:noreply, if(socket.assigns.issues == nil, do: load_issues(socket), else: socket)}
  end

  # An editor open in place under the header (#169), by the URL so a link
  # and the back button both work. Only those who can edit get one.
  defp panel(%{"panel" => "edit"} = params, socket) do
    if Authorization.can?(socket.assigns.current_scope, :edit_library),
      do: %{
        kind: :edit,
        use: params["use"],
        put_back: params["put_back"],
        track: params["track"]
      }
  end

  defp panel(%{"panel" => "revert"} = params, socket) do
    if Authorization.can?(socket.assigns.current_scope, :edit_library),
      do: %{kind: :revert, undo: params["undo"]}
  end

  defp panel(%{"panel" => "cover"}, socket) do
    if Authorization.can?(socket.assigns.current_scope, :edit_library), do: %{kind: :cover}
  end

  defp panel(%{"panel" => "rename"}, socket) do
    if Authorization.can?(socket.assigns.current_scope, :edit_library), do: %{kind: :rename}
  end

  defp panel(%{"panel" => "move"}, socket) do
    if Authorization.can?(socket.assigns.current_scope, :edit_library), do: %{kind: :move}
  end

  defp panel(%{"panel" => "add"}, socket) do
    if Authorization.can?(socket.assigns.current_scope, :edit_library), do: %{kind: :add}
  end

  defp panel(%{"panel" => "discs"}, socket) do
    if Authorization.can?(socket.assigns.current_scope, :edit_library), do: %{kind: :discs}
  end

  defp panel(%{"panel" => "convert"}, socket) do
    if Authorization.can?(socket.assigns.current_scope, :edit_library), do: %{kind: :convert}
  end

  defp panel(_params, _socket), do: nil

  # The same list as the Artist and album pages, for this Release alone.
  defp load_issues(socket) do
    accepted = Cantella.Catalogue.MissingTracks.accepted(socket.assigns.release.id)
    socket = assign(socket, :accepted_missing, accepted)

    if connected?(socket) do
      scope = socket.assigns.current_scope
      id = socket.assigns.release.id
      look = fn -> Cantella.Issues.by_release(scope, [id]) end

      # Tests look at once: a task cut off mid-query upsets their database.
      if Application.get_env(:cantella, :release_fixes_async, true) do
        # Earlier results stay up while looking again.
        socket
        |> assign(
          :issues,
          if(is_list(socket.assigns.issues), do: socket.assigns.issues, else: :loading)
        )
        |> start_async(:issues, look)
      else
        {:ok, issues} = look.()
        looked(socket, issues)
      end
    else
      socket
    end
  end

  # Stays on what's open from here, whatever joins the list before it.
  defp looked(socket, issues) do
    socket = assign(socket, :issues, issues)

    if socket.assigns.fix,
      do: socket,
      else: assign(socket, :fix, first_fix(socket.assigns))
  end

  @impl true
  def handle_async(:issues, {:ok, {:ok, issues}}, socket),
    do: {:noreply, looked(socket, issues)}

  def handle_async(:issues, _failed, socket), do: {:noreply, assign(socket, :issues, :failed)}

  @impl true
  def handle_event("acknowledge", %{"kind" => kind}, socket) do
    with %{} = reason <-
           Enum.find(socket.assigns.state.reasons, &(Atom.to_string(&1.kind) == kind)),
         :ok <-
           Cantella.Severity.Releases.acknowledge(
             socket.assigns.current_scope,
             socket.assigns.release.id,
             reason.kind
           ) do
      {:noreply, load_state(socket)}
    else
      _ -> {:noreply, put_flash(socket, :error, "That can't be acknowledged.")}
    end
  end

  def handle_event("unacknowledge", %{"kind" => kind}, socket) do
    Cantella.Severity.Releases.unacknowledge(
      socket.assigns.current_scope,
      socket.assigns.release.id,
      kind
    )

    {:noreply, load_state(socket)}
  end

  def handle_event(event, %{"ids" => ids}, socket)
      when event in ["write-unwritten", "discard-unwritten"] do
    message = handle_unwritten(event, ids, socket.assigns.current_scope)

    {:ok, release} =
      Catalogue.get_release(socket.assigns.current_scope, socket.assigns.release.id)

    {:noreply, socket |> put_flash(:info, message) |> load(release)}
  end

  def handle_event("want-upgrade", _params, socket) do
    release = socket.assigns.release

    case Cantella.Acquisition.Upgrades.want(socket.assigns.current_scope, release) do
      {:ok, _} ->
        {:noreply,
         socket |> put_flash(:info, "Wanted: something better is searched for.") |> load_upgrade()}

      _ ->
        {:noreply, put_flash(socket, :error, "That couldn't be Wanted.")}
    end
  end

  def handle_event("replaygain-write", _params, socket) do
    case Cantella.ReplayGain.write(socket.assigns.current_scope, [socket.assigns.release.id]) do
      :ok -> {:noreply, put_flash(socket, :info, "Writing ReplayGain; see Tag History.")}
      _ -> {:noreply, socket}
    end
  end

  def handle_event("toggle-track", %{"id" => track_id}, socket) do
    cond do
      socket.assigns.expanded_track_id == track_id ->
        {:noreply, assign(socket, expanded_track_id: nil, expanded_detail: nil)}

      detail = track_detail(socket, track_id) ->
        {:noreply, assign(socket, expanded_track_id: track_id, expanded_detail: detail)}

      true ->
        {:noreply, socket}
    end
  end

  def handle_event("rip-verify-now", _params, socket) do
    case Cantella.RipLogs.verify_now(socket.assigns.current_scope, socket.assigns.release.id) do
      {:ok, _} ->
        {:noreply,
         put_flash(socket, :info, "Checking this Release's files against its rip logs.")}

      {:error, _} ->
        {:noreply, socket}
    end
  end

  def handle_event("rip-read-again", _params, socket) do
    case Cantella.RipLogs.read_again(socket.assigns.current_scope, socket.assigns.release.id) do
      {:ok, _} -> {:noreply, put_flash(socket, :info, "Reading this Release's rip logs again.")}
      {:error, _} -> {:noreply, socket}
    end
  end

  def handle_event("suggestions-" <> _ = event, params, socket) do
    case handle_suggestion_event(event, params, socket.assigns.current_scope) do
      {:preview, _release_id, wanted} ->
        {:noreply, assign(socket, :previewing, wanted)}

      {kind, message} ->
        {:noreply,
         socket |> assign(:previewing, nil) |> put_flash(kind, message) |> load_discogs()}
    end
  end

  def handle_event("discogs-" <> _ = event, params, socket) do
    {kind, message} = handle_discogs_event(event, params, socket.assigns.current_scope)
    socket = socket |> put_flash(kind, message) |> load_discogs()

    case {event, socket.assigns.completionist} do
      # Tracking an album's editions takes you to the album itself.
      {"discogs-completionist", %{tracked: true} = completionist} ->
        {:noreply, push_navigate(socket, to: group_page(socket, completionist))}

      _ ->
        {:noreply, leave_editions(socket)}
    end
  end

  def handle_event("musicbrainz-" <> _ = event, params, socket) do
    {kind, message} = handle_musicbrainz_event(event, params, socket.assigns.current_scope)
    {:noreply, socket |> put_flash(kind, message) |> load_discogs()}
  end

  def handle_event("unlink-ask", %{"id" => _}, socket) do
    scope = socket.assigns.current_scope

    with %{id: _} = link <- socket.assigns.musicbrainz_link,
         {:ok, editor} <- Tagging.editor(scope, socket.assigns.release.id) do
      rows =
        for field <- @edition_fields,
            %{value: value, variants: variants} = editor.values[field],
            value not in [nil, ""],
            do: %{
              field: field,
              label: String.capitalize(Tagging.label(field)),
              value: Tagging.shown(field, value),
              files:
                variants
                |> Enum.reject(&(elem(&1, 0) in [nil, ""]))
                |> Enum.flat_map(&elem(&1, 1))
                |> length()
            }

      {:noreply, assign(socket, :unlinking, %{link: link, rows: rows})}
    else
      _ -> {:noreply, put_flash(socket, :error, "Couldn't work out what unlinking does.")}
    end
  end

  def handle_event("unlink-cancel", _params, socket),
    do: {:noreply, assign(socket, :unlinking, nil)}

  # The Editor has been told, on the page, which tags go with the edition.
  def handle_event("unlink-do", params, %{assigns: %{unlinking: %{link: link}}} = socket) do
    scope = socket.assigns.current_scope
    release = socket.assigns.release
    wanted = for f <- @edition_fields, Atom.to_string(f) in List.wrap(params["fields"]), do: f

    with :ok <- Authorization.authorize(scope, :edit_library),
         :ok <- remove_tags(scope, release, wanted),
         :ok <- MusicBrainz.unlink(scope, link.id) do
      MusicBrainz.Albums.keep_album(scope, link, release.id)

      message =
        if wanted == [],
          do: "Unlinked. The album stays linked, if MusicBrainz named it.",
          else: "Unlinked, and the tags are being removed from the files."

      {:noreply, socket |> assign(:unlinking, nil) |> put_flash(:info, message) |> load_discogs()}
    else
      _ -> {:noreply, put_flash(socket, :error, "That didn't work. Nothing was changed.")}
    end
  end

  def handle_event("unlink-do", _params, socket), do: {:noreply, socket}

  def handle_event("album-choose", %{"id" => group_id}, socket) do
    scope = socket.assigns.current_scope

    with :ok <-
           MusicBrainz.Albums.choose(
             scope,
             socket.assigns.release.id,
             socket.assigns.musicbrainz_search,
             group_id
           ) do
      {:noreply, socket |> put_flash(:info, "Linked to that album.") |> load_discogs()}
    else
      _ -> {:noreply, put_flash(socket, :error, "Couldn't link that album.")}
    end
  end

  def handle_event("master-unlink", _params, socket) do
    case Discogs.Masters.unlink(socket.assigns.current_scope, socket.assigns.release.id) do
      :ok ->
        {:noreply,
         socket |> put_flash(:info, "Unlinked the album from Discogs.") |> load_discogs()}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("album-unlink", _params, socket) do
    case MusicBrainz.Albums.unlink(socket.assigns.current_scope, socket.assigns.release.id) do
      :ok ->
        {:noreply, socket |> put_flash(:info, "Unlinked the album.") |> load_discogs()}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("uncatalogued-edit", params, socket) do
    hint =
      if params["kind"] not in [nil, ""],
        do: {params["kind"], ""},
        else: socket.assigns.uncatalogued_hint

    {:noreply,
     socket
     |> assign(uncatalogued_editing: true, uncatalogued_hint: hint)
     |> push_patch(to: ~p"/releases/#{socket.assigns.release.id}?tab=sources")}
  end

  def handle_event("uncatalogued-cancel", _params, socket),
    do: {:noreply, assign(socket, :uncatalogued_editing, false)}

  def handle_event("uncatalogued-mark", %{"kind" => kind} = params, socket) do
    scope = socket.assigns.current_scope

    case Uncatalogued.mark(scope, socket.assigns.release.id, kind, params["note"]) do
      :ok -> {:noreply, socket |> put_flash(:info, "Marked as uncatalogued.") |> reload()}
      _ -> {:noreply, put_flash(socket, :error, "That couldn't be done.")}
    end
  end

  def handle_event("uncatalogued-unmark", _params, socket) do
    case Uncatalogued.unmark(socket.assigns.current_scope, socket.assigns.release.id) do
      :ok -> {:noreply, socket |> put_flash(:info, "It's an ordinary Release again.") |> reload()}
      _ -> {:noreply, put_flash(socket, :error, "That couldn't be done.")}
    end
  end

  def handle_event("uncatalogued-dismiss", _params, socket) do
    :ok = Uncatalogued.dismiss_hint(socket.assigns.current_scope, socket.assigns.release.id)
    {:noreply, reload(socket)}
  end

  def handle_event("artwork-" <> _ = event, params, socket) do
    {kind, message} = handle_artwork_event(event, params, socket.assigns.current_scope)
    {:noreply, socket |> put_flash(kind, message) |> load_artwork()}
  end

  def handle_event("lock-field", %{"field" => field}, socket),
    do: lock_event(socket, &Locks.lock(&1, socket.assigns.release.id, lock_field(field)))

  def handle_event("unlock-field", %{"field" => field}, socket),
    do: lock_event(socket, &Locks.unlock(&1, socket.assigns.release.id, lock_field(field)))

  def handle_event("lock-all", _params, socket),
    do: lock_event(socket, &Locks.lock_all(&1, socket.assigns.release.id))

  def handle_event("unlock-all", _params, socket),
    do: lock_event(socket, &Locks.unlock(&1, socket.assigns.release.id, :all))

  def handle_event("missing-unaccept", _params, socket) do
    case Cantella.Catalogue.MissingTracks.unaccept(
           socket.assigns.current_scope,
           socket.assigns.release.id
         ) do
      :ok -> {:noreply, load_issues(socket)}
      _ -> {:noreply, put_flash(socket, :error, "Only Editors can do this.")}
    end
  end

  def handle_event("keep-lock", %{"lock" => id}, socket),
    do: lock_event(socket, &Locks.keep_new(&1, id))

  def handle_event("edition-" <> _ = event, params, socket) do
    {kind, message} = handle_edition_event(event, params, socket.assigns.current_scope)
    {:noreply, socket |> put_flash(kind, message) |> load_discogs()}
  end

  def handle_event("merge-preview", %{"other" => other}, socket) do
    scope = socket.assigns.current_scope
    release_id = socket.assigns.release.id

    result =
      if other == "all" do
        ids = [release_id | Enum.map(socket.assigns.merge_candidates, & &1.release.id)]
        ReleaseMerge.plan_many(scope, ids)
      else
        ReleaseMerge.plan(scope, release_id, other)
      end

    case result do
      {:ok, merge} ->
        {:noreply, assign(socket, :merge, merge)}

      {:error, :no_id} ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "Neither has a MusicBrainz release ID to share, so link one to MusicBrainz first."
         )}

      {:error, :unchanged} ->
        {:noreply, put_flash(socket, :error, "Their files already agree.")}

      _ ->
        {:noreply, put_flash(socket, :error, "That couldn't be merged.")}
    end
  end

  def handle_event("merge-cancel", _params, socket), do: {:noreply, assign(socket, :merge, nil)}

  def handle_event("merge-confirm", _params, %{assigns: %{merge: %{} = merge}} = socket) do
    result =
      if is_map_key(merge, :merges),
        do: ReleaseMerge.merge_many(socket.assigns.current_scope, merge),
        else: ReleaseMerge.merge(socket.assigns.current_scope, merge)

    if result == :ok or match?({:ok, _}, result) do
      {:noreply,
       socket
       |> assign(:merge, nil)
       |> put_flash(
         :info,
         "Merging: the tags are being written. This page may move to the merged album when it finishes."
       )}
    else
      {:noreply, put_flash(socket, :error, "That couldn't be merged.")}
    end
  end

  def handle_event("same-album", %{"other" => other}, socket) when other != "" do
    grouping(
      socket,
      Grouping.same_album(socket.assigns.current_scope, socket.assigns.release.id, other)
    )
  end

  def handle_event("same-album", _params, socket), do: {:noreply, socket}

  def handle_event("not-same-album", _params, socket) do
    grouping(
      socket,
      Grouping.not_same_album(socket.assigns.current_scope, socket.assigns.release.id)
    )
  end

  def handle_event("settle", %{"other" => other, "how" => how}, socket)
      when how in ~w(keep follow same apart) do
    result =
      Grouping.settle(
        socket.assigns.current_scope,
        socket.assigns.release.id,
        other,
        String.to_existing_atom(how)
      )

    grouping(socket, result)
  end

  defp grouping(socket, :ok), do: {:noreply, load_grouping(socket)}

  defp grouping(socket, {:error, _}),
    do: {:noreply, put_flash(socket, :error, "That couldn't be done.")}

  # These topics are library-wide: a bulk job (fingerprinting, artwork,
  # rip checks) sends one per album. Each section reloads at most once
  # per window, however many arrive.
  @reloads %{
    discogs: [:discogs],
    musicbrainz: [:discogs],
    acoustid: [:discogs],
    artwork: [:artwork],
    rip_logs: [:rips],
    replaygain: [:replaygain],
    release_groups: [:grouping, :discogs]
  }

  @impl true
  def handle_info({:preview_closed, message}, socket) do
    socket = assign(socket, :previewing, nil)

    socket =
      if message,
        do:
          assign(
            socket,
            :written_at,
            if(socket.assigns.tab == :metadata, do: :metadata, else: :fix)
          ),
        else: socket

    socket = if message, do: put_flash(socket, :info, message), else: socket
    {:noreply, socket}
  end

  def handle_info({:editor_closed, _how, message}, socket) do
    socket = assign(socket, :written_at, :top)
    socket = if message, do: put_flash(socket, :info, message), else: socket
    {:noreply, push_patch(socket, to: ~p"/releases/#{socket.assigns.release.id}")}
  end

  def handle_info({:revert_closed, _how, message}, socket) do
    socket = if message, do: put_flash(socket, :info, message), else: socket
    {:noreply, push_patch(socket, to: ~p"/releases/#{socket.assigns.release.id}")}
  end

  def handle_info({:cover_closed, _how, message}, socket) do
    socket = if message, do: put_flash(socket, :info, message), else: socket
    {:noreply, push_patch(socket, to: ~p"/releases/#{socket.assigns.release.id}")}
  end

  def handle_info({:rename_closed, _how, message}, socket) do
    socket = if message, do: put_flash(socket, :info, message), else: socket
    {:noreply, push_patch(socket, to: ~p"/releases/#{socket.assigns.release.id}")}
  end

  def handle_info({:rename_flash, kind, message}, socket),
    do: {:noreply, put_flash(socket, kind, message)}

  # After a merge the source is emptied, so follow the tracks to `path`.
  def handle_info({:move_closed, _how, message, path}, socket) do
    socket = if message, do: put_flash(socket, :info, message), else: socket
    here = ~p"/releases/#{socket.assigns.release.id}"

    if path && path != here,
      do: {:noreply, push_navigate(socket, to: path)},
      else: {:noreply, push_patch(socket, to: here)}
  end

  def handle_info({:move_flash, kind, message}, socket),
    do: {:noreply, put_flash(socket, kind, message)}

  # The conversion's progress has a page of its own.
  def handle_info({:convert_closed, _how, message, path}, socket) do
    socket = if message, do: put_flash(socket, :info, message), else: socket

    {:noreply,
     if(path,
       do: push_navigate(socket, to: path),
       else: push_patch(socket, to: ~p"/releases/#{socket.assigns.release.id}")
     )}
  end

  def handle_info({:convert_flash, kind, message}, socket),
    do: {:noreply, put_flash(socket, kind, message)}

  def handle_info({:cover_flash, kind, message}, socket),
    do: {:noreply, put_flash(socket, kind, message)}

  def handle_info({:revert_flash, kind, message}, socket),
    do: {:noreply, put_flash(socket, kind, message)}

  def handle_info({:editor_flash, kind, message}, socket),
    do: {:noreply, put_flash(socket, kind, message)}

  # A fix made in one of the Issues lists: look again, so the others agree.
  def handle_info(:issues_changed, socket), do: {:noreply, load_issues(socket)}

  def handle_info({topic, :changed}, socket) when is_map_key(@reloads, topic) do
    pending = socket.assigns[:reload_pending] || MapSet.new()
    sections = Map.fetch!(@reloads, topic)

    case Application.get_env(:cantella, :release_page_reload_ms, 500) do
      0 ->
        {:noreply, reload_sections(socket, sections)}

      ms ->
        if MapSet.size(pending) == 0, do: Process.send_after(self(), :reload_pending, ms)
        {:noreply, assign(socket, :reload_pending, MapSet.union(pending, MapSet.new(sections)))}
    end
  end

  def handle_info(:reload_pending, socket) do
    pending = socket.assigns[:reload_pending] || MapSet.new()

    {:noreply,
     socket |> assign(:reload_pending, MapSet.new()) |> reload_sections(MapSet.to_list(pending))}
  end

  # A Rename moves files, which changes the Copies' folders.
  def handle_info({:rename, _rename}, socket) do
    case Catalogue.get_release(socket.assigns.current_scope, socket.assigns.release.id) do
      {:ok, release} -> {:noreply, load(socket, release)}
      {:error, _} -> {:noreply, socket}
    end
  end

  # Tags being written change the files, and then the catalogue.
  # A file at a time: only the count has moved on, until it's done.
  def handle_info({:tag_change, %{status: :running, kind: kind} = change}, socket)
      when kind != :move do
    {:noreply,
     socket
     |> assign(:watched, change.id)
     |> assign(:change, recent(Tagging.latest_change(socket.assigns.release.id)))}
  end

  def handle_info({:tag_change, change}, socket) do
    socket =
      if change.status == :pending, do: assign(socket, :watched, change.id), else: socket

    case Catalogue.get_release(socket.assigns.current_scope, socket.assigns.release.id) do
      {:ok, release} ->
        {:noreply, load(socket, release)}

      # Merged into another Release: follow its tracks there.
      {:error, _} ->
        case change.kind == :move && Move.landed(change) do
          id when is_binary(id) ->
            {:noreply,
             socket
             |> put_flash(:info, change.summary)
             |> push_navigate(to: ~p"/releases/#{id}")}

          _ ->
            {:noreply, push_navigate(socket, to: ~p"/releases")}
        end
    end
  end

  defp reload_sections(socket, sections) do
    [:grouping, :discogs, :artwork, :rips, :replaygain]
    |> Enum.reduce(socket, fn section, socket ->
      if section in sections, do: reload_section(socket, section), else: socket
    end)
    |> refresh_fixes()
  end

  defp reload_section(socket, :grouping), do: load_grouping(socket)
  defp reload_section(socket, :discogs), do: load_discogs(socket)
  defp reload_section(socket, :artwork), do: load_artwork(socket)
  defp reload_section(socket, :rips), do: load_rips(socket)

  defp reload_section(socket, :replaygain),
    do: assign(socket, :replaygain, Cantella.ReplayGain.compared(socket.assigns.release.id))

  defp load(socket, release) do
    socket
    |> assign(:release, release)
    |> assign(:copies, Catalogue.copies(release))
    |> assign(:discs, Enum.group_by(release.tracks, & &1.disc_number) |> Enum.sort())
    |> assign(:change, recent(Tagging.latest_change(release.id)))
    |> assign(:value_rows, Tagging.release_value_rows(release))
    |> assign(:unwritten, Tagging.unwritten(release_id: release.id))
    |> assign(:rename, recent(Renaming.latest(release.id)))
    |> assign(:mismatched, Renaming.mismatched(release))
    |> assign(:unnameable, Renaming.unnameable(release))
    |> load_rips()
    |> assign(:replaygain, Cantella.ReplayGain.compared(release.id))
    |> load_grouping()
    |> load_discogs()
    |> load_artwork()
    |> load_collection()
    |> assign(:uncatalogued_hint, Uncatalogued.hint(release))
    |> assign(:uncatalogued_editing, false)
    |> assign(:expanded_track_id, nil)
    |> assign(:expanded_detail, nil)
    |> load_upgrade()
    |> load_state()
    |> refresh_fixes()
  end

  defp load_state(%{assigns: %{release: release, current_scope: scope}} = socket) do
    assign(socket,
      state: Cantella.Severity.Releases.states(scope)[release.id],
      borders: Cantella.Severity.borders?(scope),
      acknowledged: Cantella.Severity.Releases.acknowledged(release.id)
    )
  end

  defp refresh_fixes(socket),
    do: if(socket.assigns[:issues], do: load_issues(socket), else: socket)

  # Best file for a Track, with the same facts the file page shows.
  defp track_detail(socket, track_id) do
    track = Enum.find(socket.assigns.release.tracks, &(&1.id == track_id))
    file = track && List.first(FileType.best_first(track.audio_files || []))

    with %{} <- file,
         {:ok, file} <- Library.get_audio_file(socket.assigns.current_scope, file.id),
         {:ok, versions} <- Library.list_versions(socket.assigns.current_scope, file) do
      facts = Cantella.FileFacts.for_file(socket.assigns.current_scope, file)

      %{
        file: file,
        facts: facts,
        baseline: TagSnapshots.get_baseline(file),
        versions: versions,
        value_rows: Tagging.file_value_rows(file)
      }
    else
      _ -> nil
    end
  end

  defp lock_field(name), do: Enum.find(Locks.release_fields(), &(to_string(&1) == name))

  defp lock_event(socket, fun) do
    case fun.(socket.assigns.current_scope) do
      :ok ->
        {:noreply,
         assign(socket, :value_rows, Tagging.release_value_rows(socket.assigns.release))}

      _ ->
        {:noreply, put_flash(socket, :error, "That can't be locked.")}
    end
  end

  # Held below its cutoff (#124), and whether an upgrade is Wanted.
  defp load_upgrade(socket) do
    release = socket.assigns.release
    alias Cantella.Acquisition.{Rules, Upgrades}

    held = Upgrades.held(release.id)
    profile = Rules.profiles(release.artist_id).quality

    upgrade =
      if held && release.artist_id && profile && !Rules.cutoff_met?(profile, held) &&
           !release.uncatalogued_kind,
         do: %{held: held, cutoff: profile.cutoff, wanted: Upgrades.wanted(release.id)}

    assign(socket, :upgrade, upgrade)
  end

  defp load_rips(socket) do
    id = socket.assigns.release.id

    assign(socket,
      rip_logs: Cantella.RipLogs.for_release(id),
      rip_verifications: Cantella.RipLogs.verifications(id),
      rip_lookups: Cantella.RipLogs.lookups(id)
    )
  end

  defp reload(socket) do
    {:ok, release} =
      Catalogue.get_release(socket.assigns.current_scope, socket.assigns.release.id)

    load(socket, release)
  end

  # The User's own Discogs collection items of this album (#26): this
  # edition, and the others they own.
  defp load_collection(socket) do
    rows =
      Cantella.Discogs.Collection.for_release(
        socket.assigns.current_scope,
        socket.assigns.release.id
      )

    media = fn status ->
      for(
        row <- rows,
        row.status == status,
        media <- Cantella.Discogs.Collection.media(row.item),
        uniq: true,
        do: media
      )
    end

    assign(socket,
      collection_media: media.(:edition),
      collection_others: media.(:album)
    )
  end

  defp load_artwork(socket),
    do: assign(socket, :artwork, Cantella.Artwork.for_release(socket.assigns.release.id))

  # The Release may be gone, merged into another a moment ago.
  defp load_grouping(socket) do
    case Catalogue.find_release(socket.assigns.release.id) do
      nil ->
        assign(socket,
          editions: [],
          same_album_choices: [],
          disagreements: [],
          merge_candidates: [],
          unlinking: nil,
          merge: nil
        )

      release ->
        load_grouping(socket, release)
    end
  end

  defp load_grouping(socket, release) do
    editions = Grouping.editions(release)
    in_group = MapSet.new([release.id | Enum.map(editions, & &1.id)])

    choices =
      if Authorization.can?(socket.assigns.current_scope, :edit_library) and release.artist_id do
        {:ok, releases} =
          Catalogue.choose_releases(socket.assigns.current_scope, "",
            artist_id: release.artist_id,
            except: release.id
          )

        Enum.reject(releases, &MapSet.member?(in_group, &1.id))
      else
        []
      end

    assign(socket,
      editions: editions,
      same_album_choices: choices,
      disagreements: Grouping.disagreements(release.id),
      merge_candidates:
        if(Authorization.can?(socket.assigns.current_scope, :edit_library),
          do: ReleaseMerge.candidates(release),
          else: []
        ),
      merge: nil,
      unlinking: nil
    )
  end

  # The Completionist setting of the album this Release is, when the
  # artist's Discography knows it: `%{subject, value}`.
  defp completionist_of(_scope, nil), do: nil
  defp completionist_of(_scope, %{artist_id: nil}), do: nil

  defp completionist_of(scope, %{id: id, artist_id: artist_id}) do
    with %{sections: sections} <- Cantella.Discogs.Checklist.checklist(scope, artist_id),
         %{item: item} = entry <-
           sections
           |> Enum.flat_map(&elem(&1, 1))
           |> Enum.find(fn entry ->
             entry.item.item_type in ["master", "release-group"] and
               Enum.any?(entry.owned, &(&1.id == id))
           end) do
      %{
        subject: item.discogs_id,
        value: entry.completionist,
        tracked: entry.tracked,
        score: entry.versions && entry.edition_score,
        entry: entry
      }
    else
      _ -> nil
    end
  end

  defp load_discogs(socket) do
    id = socket.assigns.release.id
    release = Catalogue.find_release(id)
    album_link = MusicBrainz.Albums.linked(id)
    musicbrainz_search = Editions.search_for(id, "musicbrainz")

    album_choices =
      if is_nil(MusicBrainz.linked("release", id)) and is_nil(album_link),
        do: MusicBrainz.Albums.choices(musicbrainz_search),
        else: []

    assign(socket,
      completionist: completionist_of(socket.assigns.current_scope, release),
      discogs_configured: Discogs.configured?(),
      discogs_link: Discogs.linked("release", id),
      discogs_master: Discogs.Masters.linked(id),
      discogs_conflict: Discogs.conflict("release", id),
      discogs_unlinked: Discogs.unlinked_tag_id(id),
      edition_search: Editions.search_for(id, "discogs"),
      musicbrainz_configured: MusicBrainz.configured?(),
      musicbrainz_link: MusicBrainz.linked("release", id),
      musicbrainz_album: album_link,
      album_choices: album_choices,
      musicbrainz_conflict: MusicBrainz.conflict("release", id),
      musicbrainz_search: musicbrainz_search,
      suggestions: if(release, do: Cantella.Suggestions.for_release(release), else: []),
      track_suggestions:
        if(release, do: Cantella.Suggestions.tracks_for_release(release), else: []),
      differences: if(release, do: Cantella.Suggestions.differences(release), else: []),
      grouping_suggestions: Cantella.Suggestions.grouping(release_id: id)
    )
  end

  @impl true
  def render(assigns) do
    can_edit = Authorization.can?(assigns.current_scope, :edit_library)

    edition_count = 1 + length(assigns.editions)

    assigns =
      assign(assigns,
        tabs: @tabs,
        can_edit: can_edit,
        chips: extra_chips(assigns),
        fixes: fixes(assigns, can_edit),
        tab_counts: tab_counts(assigns, can_edit),
        accuracy_by_file:
          accuracy_by_file(
            assigns.rip_logs,
            assigns.rip_verifications,
            assigns.rip_lookups
          ),
        replaygain_by_file: replaygain_by_file(assigns.replaygain),
        edition_count: edition_count,
        group_path:
          if(edition_count > 1 and assigns.release.release_group_id,
            do: ~p"/albums/#{assigns.release.release_group_id}"
          )
      )

    assigns = assign(assigns, :title_path, title_path(assigns))
    assigns = assign(assigns, :selected, selected(assigns.fixes, assigns.fix))

    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
      <.release_header
        release={@release}
        discs={@discs}
        upgrade={@upgrade}
        collection_media={@collection_media}
        collection_others={@collection_others}
        can_edit={@can_edit}
        edition_count={@edition_count}
        group_path={@group_path}
        title_path={@title_path}
        state={if @borders, do: @state}
      >
        <:badges :if={@completionist}>
          <.completionist_pill
            level="master"
            subject={@completionist.subject}
            value={@completionist.value}
            effective={@completionist.tracked}
          />
          <.link
            :if={@completionist.tracked}
            id="badge-completionist-editions"
            patch={~p"/releases/#{@release.id}?tab=editions"}
            class="badge badge-sm badge-ghost gap-1 border-base-300 hover:border-base-content/40"
          >
            <span :if={!@completionist.score} class="loading loading-spinner loading-xs" />
            <span :if={!@completionist.score}>Fetching editions…</span>
            <span :if={@completionist.score}>
              {@completionist.score.owned} of {@completionist.score.total} editions owned
            </span>
          </.link>
        </:badges>
      </.release_header>

      <.release_state_panel state={@state} acknowledged={@acknowledged} can_edit={@can_edit} />

      <.box_notice release={@release} />

      <.change_status
        :if={progress(@change, @watched) && @written_at == :top}
        change={@change}
      />

      <.open_panel :if={@panel} panel={@panel} scope={@current_scope} release_id={@release.id} />

      <p
        :if={@accepted_missing != []}
        id="accepted-missing"
        class="flex flex-wrap items-center gap-2 text-sm text-muted"
      >
        {missing_sentence(@accepted_missing)}
        <button
          :if={@can_edit}
          type="button"
          id="missing-unaccept"
          phx-click="missing-unaccept"
          class="link"
        >
          Undo
        </button>
      </p>

      <.to_fix
        fixes={@fixes}
        selected={@selected}
        entry={entry(@issues)}
        progress={@written_at == :fix && progress(@change, @watched)}
        release={@release}
        album_choices={@album_choices}
        suggestions={@suggestions}
        tracks={@track_suggestions}
        unwritten={@unwritten}
        can_edit={@can_edit}
        scope={@current_scope}
        previewing={@previewing}
        artwork={@artwork}
      />

      <.problem_chips chips={@chips} />

      <.merge_candidates candidates={@merge_candidates} merge={@merge} can_edit={@can_edit} />
      <.tabs>
        <:tab
          :for={{tab, label} <- visible_tabs(@tabs, @completionist)}
          id={"release-tab-#{tab}"}
          patch={
            if tab == :tracks,
              do: ~p"/releases/#{@release.id}",
              else: ~p"/releases/#{@release.id}?tab=#{tab}"
          }
          active={@tab == tab}
          count={@tab_counts[tab]}
        >
          {label}
        </:tab>
      </.tabs>

      <div id="release-panel-tracks" class={[@tab != :tracks && "hidden"]}>
        <.tracks_layout
          discs={@discs}
          release={@release}
          can_edit={@can_edit}
          accuracy_by_file={@accuracy_by_file}
          replaygain_by_file={@replaygain_by_file}
          expanded_track_id={@expanded_track_id}
          expanded_detail={@expanded_detail}
        />
      </div>

      <div
        :if={@completionist && @completionist.tracked && @release.artist}
        id="release-panel-editions"
        class={[@tab != :editions && "hidden"]}
      >
        <.editions entry={@completionist.entry} artist={@release.artist} />
      </div>

      <.metadata_panel
        writing={writing?(progress(@change, @watched))}
        progress={@written_at == :metadata && progress(@change, @watched)}
        can_edit={@can_edit}
        disagreements={@disagreements}
        editions={@editions}
        grouping_suggestions={@grouping_suggestions}
        selected={@selected}
        release={@release}
        same_album_choices={@same_album_choices}
        suggestions={@suggestions}
        tab={@tab}
        track_suggestions={@track_suggestions}
        value_rows={@value_rows}
        scope={@current_scope}
        previewing={@previewing}
      />

      <.sources_panel
        album_choices={@album_choices}
        artwork={@artwork}
        can_edit={@can_edit}
        differences={@differences}
        discogs_configured={@discogs_configured}
        discogs_conflict={@discogs_conflict}
        discogs_link={@discogs_link}
        discogs_master={@discogs_master}
        discogs_unlinked={@discogs_unlinked}
        edition_search={@edition_search}
        musicbrainz_album={@musicbrainz_album}
        musicbrainz_configured={@musicbrainz_configured}
        musicbrainz_conflict={@musicbrainz_conflict}
        musicbrainz_link={@musicbrainz_link}
        musicbrainz_search={@musicbrainz_search}
        selected={@selected}
        release={@release}
        tab={@tab}
        uncatalogued_editing={@uncatalogued_editing}
        uncatalogued_hint={@uncatalogued_hint}
        unlinking={@unlinking}
      />

      <.files_panel
        artwork={@artwork}
        shown_above={progress(@change, @watched) != nil}
        can_edit={@can_edit}
        change={@change}
        copies={@copies}
        mismatched={@mismatched}
        selected={@selected}
        release={@release}
        rename={@rename}
        replaygain={@replaygain}
        rip_logs={@rip_logs}
        rip_lookups={@rip_lookups}
        rip_verifications={@rip_verifications}
        tab={@tab}
        unwritten={@unwritten}
      />
    </Layouts.app>
    """
  end

  # Shown while it's written and for an hour after.
  attr :panel, :map, required: true
  attr :scope, :any, required: true
  attr :release_id, :string, required: true

  # The panel the Editor opened from the release's menu, in place of the page's top.
  defp open_panel(%{panel: %{kind: :edit}} = assigns) do
    ~H"""
    <.live_component
      module={CantellaWeb.Catalogue.ReleaseEditorComponent}
      id="release-editor"
      scope={@scope}
      release_id={@release_id}
      use={@panel.use}
      put_back={@panel.put_back}
      focus_track={@panel.track}
    />
    """
  end

  defp open_panel(%{panel: %{kind: :revert}} = assigns) do
    ~H"""
    <.live_component
      module={CantellaWeb.Catalogue.RevertComponent}
      id="revert"
      scope={@scope}
      ref={{:release, @release_id}}
      undo={@panel.undo}
    />
    """
  end

  defp open_panel(%{panel: %{kind: :cover}} = assigns) do
    ~H"""
    <.live_component
      module={CantellaWeb.Catalogue.CoverComponent}
      id="cover-panel"
      scope={@scope}
      release_id={@release_id}
    />
    """
  end

  defp open_panel(%{panel: %{kind: :rename}} = assigns) do
    ~H"""
    <.live_component
      module={CantellaWeb.Catalogue.RenameComponent}
      id="rename-panel-host"
      scope={@scope}
      release_id={@release_id}
    />
    """
  end

  defp open_panel(%{panel: %{kind: :move}} = assigns) do
    ~H"""
    <.live_component
      module={CantellaWeb.Catalogue.MoveComponent}
      id="move-panel-host"
      scope={@scope}
      release_id={@release_id}
    />
    """
  end

  defp open_panel(%{panel: %{kind: :add}} = assigns) do
    ~H"""
    <.live_component
      module={CantellaWeb.Catalogue.AddFilesComponent}
      id="add-files-host"
      scope={@scope}
      release_id={@release_id}
    />
    """
  end

  defp open_panel(%{panel: %{kind: :discs}} = assigns) do
    ~H"""
    <.live_component
      module={CantellaWeb.Catalogue.DiscsComponent}
      id="discs-host"
      scope={@scope}
      release_id={@release_id}
    />
    """
  end

  defp open_panel(%{panel: %{kind: :convert}} = assigns) do
    ~H"""
    <.live_component
      module={CantellaWeb.Catalogue.ConvertComponent}
      id="convert-panel-host"
      scope={@scope}
      release_ids={[@release_id]}
    />
    """
  end

  # Any other panel kind has nothing to show here.
  defp open_panel(assigns), do: ~H""

  defp recent(nil), do: nil
  defp recent(%{status: status} = change) when status in [:pending, :running], do: change

  defp recent(change),
    do: if(DateTime.diff(DateTime.utc_now(), change.updated_at) < 3600, do: change)

  defp remove_tags(_scope, _release, []), do: :ok

  defp remove_tags(scope, release, fields) do
    with {:ok, editor} <- Tagging.editor(scope, release.id),
         edits = %{release: Map.new(fields, &{&1, nil}), tracks: %{}},
         {:ok, plan} <- Tagging.plan(scope, editor.release, edits, ignore_locks: true) do
      if plan.files == [],
        do: :ok,
        else:
          (case Tagging.create_change(scope, editor.release, plan) do
             {:ok, _} -> :ok
             other -> other
           end)
    end
  end

  defp tab_path(release_id, :tracks), do: ~p"/releases/#{release_id}"
  defp tab_path(release_id, tab), do: ~p"/releases/#{release_id}?tab=#{tab}"

  defp entry([entry]), do: entry
  defp entry(_not_loaded), do: nil

  # What to fix, in the order that works.
  defp fixes(assigns, can_edit) do
    ReleaseToFix.items(%{
      entry: entry(assigns.issues),
      can_edit: can_edit,
      needs_link: needs_source_link?(assigns),
      albums: assigns.album_choices,
      suggestions: length(assigns.suggestions) + length(assigns.track_suggestions),
      suggested: Enum.map(assigns.suggestions, & &1.field),
      grouping: length(assigns.grouping_suggestions),
      conflicts:
        Enum.count([assigns.discogs_conflict, assigns.musicbrainz_conflict], &(&1 != nil)),
      unwritten: length(assigns.unwritten),
      mismatched: assigns.mismatched,
      unnameable: assigns.unnameable,
      artwork: if(artwork_attention?(assigns.artwork), do: 1, else: 0),
      replaygain: Enum.count(assigns.replaygain, &(&1.status in [:missing, :outdated]))
    })
  end

  defp first_fix(assigns) do
    can_edit = Authorization.can?(assigns.current_scope, :edit_library)

    case fixes(assigns, can_edit) do
      [%{key: key} | _] -> to_string(key)
      [] -> nil
    end
  end

  # The one asked for while there's still something to do there, else the
  # first.
  defp selected(fixes, fix) do
    case Enum.find(fixes, List.first(fixes), &(to_string(&1.key) == fix)) do
      nil -> nil
      item -> item.key
    end
  end

  attr :fixes, :list, required: true
  attr :selected, :atom, required: true
  attr :entry, :map, default: nil
  attr :release, :any, required: true
  attr :album_choices, :list, default: []
  attr :suggestions, :list, required: true
  attr :tracks, :list, required: true
  attr :unwritten, :list, required: true
  attr :can_edit, :boolean, required: true
  attr :scope, :any, required: true
  attr :previewing, :string, default: nil
  attr :progress, :any, default: nil
  attr :artwork, :map, default: nil

  # Everything there is to fix, one open at a time.
  defp to_fix(assigns) do
    index = Enum.find_index(assigns.fixes, &(&1.key == assigns.selected)) || 0
    first = List.first(assigns.fixes)

    assigns =
      assign(assigns,
        index: index,
        item: Enum.at(assigns.fixes, index),
        now: first && first.stage
      )

    ~H"""
    <section
      :if={@fixes != [] or @progress}
      id="next-steps"
      class="panel space-y-3 border-primary/40"
    >
      <h2 :if={@fixes != []} class="font-semibold">What to do next</h2>
      <nav :if={@fixes != []} id="release-to-fix" class="flex flex-wrap gap-2">
        <.link
          :for={{item, i} <- Enum.with_index(@fixes, 1)}
          id={"release-issues-#{@release.id}-#{item.key}-toggle"}
          patch={~p"/releases/#{@release.id}?fix=#{item.key}"}
          aria-current={item.key == @selected && "true"}
          title={
            item.stage != @now &&
              "Best after #{String.downcase(Cantella.Issues.stage_name(@now))} are sorted"
          }
          class={[
            "btn btn-sm",
            if(item.key == @selected, do: "btn-primary", else: "btn-ghost border-base-300"),
            (item.key != @selected and item.stage != @now) && "text-muted"
          ]}
        >
          <span class="tabular-nums opacity-60">{i}.</span>
          {item.label}
          <span :if={item.count && item.count > 1} class="badge badge-sm">{item.count}</span>
        </.link>
      </nav>

      <.change_status :if={@progress} change={@progress} />

      <div :if={@item} id={"next-step-#{@index + 1}"} class="space-y-3">
        <p :if={@item.sentence} class="text-sm">
          <span :if={@item.stage == :shape}>Sort out the files first:</span>
          {@item.sentence}
          <span :if={@item.stage != @now} class="text-muted">
            · Best after {String.downcase(Cantella.Issues.stage_name(@now))} are sorted.
          </span>
        </p>

        <%= case @selected do %>
          <% :album -> %>
            <.album_choice choices={@album_choices} release_id={@release.id} />
          <% :suggestions -> %>
            <%!-- What was ticked is on its way: no form until it's written. --%>
            <.suggested_values
              :if={not writing?(@progress)}
              id="suggested"
              release={@release}
              suggestions={@suggestions}
              tracks={@tracks}
              heading={false}
              scope={@scope}
              preview={@previewing}
            />
          <% :waiting_tags -> %>
            <.unwritten_changes
              id="unwritten-changes"
              unwritten={@unwritten}
              can_edit={@can_edit}
            />
          <% key -> %>
            <.artwork_note :if={key == :artwork && @artwork} row={@artwork} can_edit={@can_edit} />
            <p :if={key == :unlinked} class="text-sm">
              <.link patch={~p"/releases/#{@release.id}?tab=sources"} class="btn btn-sm">
                Find it
              </.link>
            </p>
            <.live_component
              module={CantellaWeb.Catalogue.ReleaseIssuesComponent}
              id={"release-issues-#{@release.id}"}
              scope={@scope}
              entry={component_entry(@entry, @release, @suggestions)}
              show={key}
              header={false}
            />
        <% end %>
      </div>
    </section>
    """
  end

  defp component_entry(nil, release, _suggestions),
    do: %{release: release, fields: [], problems: [], stage: nil}

  defp component_entry(entry, _release, suggestions),
    do: %{entry | fields: ReleaseToFix.fields(entry, Enum.map(suggestions, & &1.field))}

  # The change to show up where the Editor is: one being written, or one
  # they watched being written.
  defp progress(%{status: status} = change, _watched) when status in [:pending, :running],
    do: change

  defp progress(%{id: id} = change, id), do: change
  defp progress(_change, _watched), do: nil

  defp writing?(%{status: status}), do: status in [:pending, :running]
  defp writing?(_), do: false

  # Things to know about that aren't on the list of fixes.
  defp extra_chips(assigns) do
    id = assigns.release.id

    []
    |> maybe_chip(incomplete_copies?(assigns), %{
      id: "chip-copies",
      label: "Copy is missing tracks",
      patch: tab_path(id, :files),
      icon: "hero-square-2-stack-mini",
      tone: :warning
    })
    |> maybe_chip(assigns.upgrade != nil and assigns.upgrade.wanted != true, %{
      id: "chip-upgrade",
      label: "Could be better quality",
      patch: tab_path(id, :tracks),
      icon: "hero-arrow-up-circle-mini",
      tone: :warning
    })
  end

  defp maybe_chip(chips, true, chip), do: chips ++ [chip]
  defp maybe_chip(chips, false, _chip), do: chips

  # Needs a link only when no source knows the album at all: one source's
  # album (or edition) is enough to fill in the gaps.
  defp needs_source_link?(assigns) do
    (assigns.discogs_configured or assigns.musicbrainz_configured) and
      Enum.all?(
        [
          assigns.discogs_link,
          assigns.discogs_conflict,
          assigns.discogs_master,
          assigns.musicbrainz_link,
          assigns.musicbrainz_conflict,
          assigns.musicbrainz_album
        ],
        &is_nil/1
      )
  end

  defp incomplete_copies?(%{copies: copies, release: release}) do
    Enum.any?(copies, &(&1.tracks < length(release.tracks)))
  end

  defp replaygain_attention?(sets),
    do: Enum.any?(sets, &(&1.status in [:missing, :outdated]))

  defp rip_attention?(%{rip_logs: logs, rip_verifications: verifications}) do
    # verifications is `%{audio_file_id => Verification}` (#rips).
    Enum.any?(logs, &(&1.problems not in [nil, []])) or
      Enum.any?(verifications, fn {_id, v} -> v.verdict == :mismatch end)
  end

  # AccurateRip/CTDB answers keyed by the Audio File each log track describes.
  defp accuracy_by_file(logs, verifications, lookups) do
    for log <- logs,
        track <- log.tracks || [],
        id <- track["audio_file_ids"] || [],
        v = Map.get(verifications, id),
        acc = Cantella.RipLogs.accuracy(log, track, v, lookups),
        into: %{} do
      {id, acc}
    end
  end

  # ReplayGain glance status keyed by Audio File.
  defp replaygain_by_file(sets) do
    for %{set: set, files: rows} <- sets,
        row <- rows,
        badge = replaygain_file_badge(row, set),
        into: %{} do
      {row.file.id, badge}
    end
  end

  defp replaygain_file_badge(%{tags: tags, measured: measured}, set) do
    cond do
      is_nil(tags.track_gain) or is_nil(tags.album_gain) ->
        %{tone: :warning, title: "No ReplayGain, or only some of it"}

      tags.version == 1 ->
        %{tone: :warning, title: "ReplayGain 1"}

      outdated_gains?(tags, measured, set) ->
        %{tone: :warning, title: "ReplayGain is out of date"}

      true ->
        %{tone: :ok, title: "ReplayGain is up to date"}
    end
  end

  defp outdated_gains?(tags, %{"lufs" => lufs}, %{album_lufs: album})
       when is_number(lufs) and is_number(album) do
    abs(tags.track_gain - Cantella.ReplayGain.gain(lufs)) > 1.0 or
      abs(tags.album_gain - Cantella.ReplayGain.gain(album)) > 1.0
  end

  defp outdated_gains?(_tags, _measured, _set), do: false

  # Turning Completionist off takes the Editions tab away, so leave it for the
  # Release's own page.
  defp leave_editions(%{assigns: %{tab: :editions, completionist: completionist}} = socket)
       when completionist == nil or not completionist.tracked,
       do: push_patch(socket, to: ~p"/releases/#{socket.assigns.release.id}")

  defp leave_editions(socket), do: socket

  # Where the title leads: the album's editions, wherever they're listed.
  defp title_path(%{group_path: group_path}) when is_binary(group_path), do: group_path

  defp title_path(
         %{completionist: %{tracked: true} = completionist, release: %{artist: %{}}} = assigns
       ),
       do: group_page(assigns, completionist)

  defp title_path(%{completionist: %{entry: %{item: item}}, release: %{artist: %{id: id}}}),
    do:
      ~p"/artists/#{id}?tab=discography" <>
        "#item-#{item.item_type}-#{item.discogs_id}"

  defp title_path(_assigns), do: nil

  # The album's own page: its tracks, then every edition.
  defp group_page(%{release: %{artist: %{id: id}}}, %{entry: %{item: item}}),
    do: ~p"/artists/#{id}/albums/#{item.item_type}/#{item.discogs_id}"

  defp group_page(%{assigns: assigns}, completionist), do: group_page(assigns, completionist)

  # Editions is there only when the album's editions are being tracked.
  defp visible_tabs(tabs, %{tracked: true}), do: tabs
  defp visible_tabs(tabs, _completionist), do: Keyword.delete(tabs, :editions)

  defp tab_counts(assigns, can_edit) do
    %{
      tracks: nil,
      editions: nil,
      metadata:
        count_if(
          can_edit,
          length(assigns.suggestions) + length(assigns.track_suggestions) +
            length(assigns.grouping_suggestions)
        ),
      sources:
        count_if(
          true,
          if(assigns.discogs_conflict || assigns.musicbrainz_conflict, do: 1, else: 0) +
            if(can_edit and needs_source_link?(assigns), do: 1, else: 0)
        ),
      files:
        count_if(
          true,
          if(assigns.unwritten != [], do: 1, else: 0) +
            if(assigns.mismatched > 0, do: 1, else: 0) +
            if(incomplete_copies?(assigns), do: 1, else: 0) +
            if(replaygain_attention?(assigns.replaygain), do: 1, else: 0) +
            if(rip_attention?(assigns), do: 1, else: 0)
        )
    }
  end

  defp count_if(_ok, 0), do: nil
  defp count_if(true, n) when n > 0, do: n
  defp count_if(false, _n), do: nil

  attr :release, :any, required: true

  # Whether this copy is boxed, or the album is also held in a box.
  defp box_notice(assigns) do
    holding = Cantella.BoxSets.holding_album(assigns.release.release_group_id)
    {own, others} = Enum.split_with(holding, fn {_, id} -> id == assigns.release.id end)

    alone? =
      own != [] and
        not Cantella.Catalogue.held_on_its_own?(assigns.release.release_group_id)

    assigns = assign(assigns, own: own, others: others, alone?: alone?)

    ~H"""
    <p :for={{box, _} <- @own} id="release-in-box" class="alert text-sm">
      <.icon name="hero-archive-box" class="size-5" />
      <span>
        Part of the box set <.link navigate={~p"/box-sets/#{box.id}"} class="link">{box.name}</.link>. {if @alone?,
          do: "You don't have it on its own."}
      </span>
    </p>
    <p :for={{box, id} <- @others} id={"release-also-boxed-#{box.id}"} class="alert text-sm">
      <.icon name="hero-archive-box" class="size-5" />
      <span>
        Also in the box set <.link navigate={~p"/box-sets/#{box.id}"} class="link">{box.name}</.link>: <.link
          navigate={~p"/releases/#{id}"}
          class="link"
        >see that copy</.link>.
      </span>
    </p>
    """
  end

  # "Disc 19 (all 20 tracks) of this edition isn't here, and you've said
  # that's all you have."
  defp missing_sentence(missing) do
    {what, plural?} = Cantella.Catalogue.MissingTracks.describe(missing)

    "#{what} of this edition #{if plural?, do: "aren't", else: "isn't"} here, and you've said that's all you have."
  end

  defp files_panel(assigns) do
    ~H"""
    <div id="release-panel-files" class={["space-y-4", @tab != :files && "hidden"]}>
      <.change_status :if={@change && !@shown_above} change={@change} />
      <.rename_status :if={@rename} rename={@rename} />
      <%!-- A cover still to be dealt with is under What to do next instead. --%>
      <.artwork_note
        :if={
          @artwork && not artwork_attention?(@artwork) &&
            (@artwork.kept or @artwork.check.extras != [])
        }
        row={@artwork}
        can_edit={@can_edit}
      />
      <.unwritten_changes
        :if={@selected != :waiting_tags}
        id="unwritten-changes"
        unwritten={@unwritten}
        can_edit={@can_edit}
      />

      <p :if={@mismatched > 0} id="naming-note" class="text-sm text-muted">
        <.icon name="hero-document-text" class="size-4" />
        {ngettext(
          "1 file name doesn't match your Naming Pattern",
          "%{count} file names don't match your Naming Pattern",
          @mismatched
        )}
        <.link :if={@can_edit} patch={~p"/releases/#{@release.id}?panel=rename"} class="link">
          · Rename files…
        </.link>
      </p>

      <ul :if={length(@copies) > 1} id="copies" class="flex flex-wrap gap-2" aria-label="Copies">
        <li
          :for={copy <- @copies}
          data-format={copy.type.format}
          class={[
            "rounded-box border px-3 py-1.5 text-xs",
            if(copy.tracks < length(@release.tracks),
              do: "border-warning/50 bg-warning/5",
              else: "border-base-300"
            )
          ]}
        >
          <span class="font-semibold">{Format.file_type(copy.type)}</span>
          <span class="text-subtle">
            · {copy.tracks} of {length(@release.tracks)} tracks
          </span>
          <span class="font-mono text-muted" title={Enum.join(copy.folders, "\n")}>
            · {hd(copy.folders)}<span :if={length(copy.folders) > 1}>
              +{length(copy.folders) - 1}
            </span>
          </span>
        </li>
      </ul>

      <.replaygain :if={@replaygain != []} sets={@replaygain} can_edit={@can_edit} />

      <.rip_summary
        :if={@rip_logs != []}
        logs={@rip_logs}
        verifications={@rip_verifications}
        lookups={@rip_lookups}
        can_edit={@can_edit}
      />
      <.empty
        :if={
          is_nil(@change) and is_nil(@rename) and @unwritten == [] and @mismatched == 0 and
            @copies == [] and @replaygain == [] and @rip_logs == []
        }
        id="release-files-empty"
      >
        No file notes for this Release.
      </.empty>
    </div>
    """
  end

  defp sources_panel(assigns) do
    ~H"""
    <div id="release-panel-sources" class={["space-y-4", @tab != :sources && "hidden"]}>
      <.uncatalogued
        release={@release}
        hint={@uncatalogued_hint}
        editing={@uncatalogued_editing}
        can_edit={@can_edit}
      />
      <.discogs_conflict
        :if={@discogs_conflict}
        conflict={@discogs_conflict}
        current={@discogs_link}
        can_edit={@can_edit}
      />
      <.discogs_link :if={@discogs_link} link={@discogs_link} can_edit={@can_edit} />
      <.discogs_master_link
        :if={@discogs_master && !@discogs_link}
        link={@discogs_master}
        release_id={@release.id}
        can_edit={@can_edit}
      />
      <p
        :if={!@discogs_link && @discogs_unlinked}
        id="discogs-unlinked-note"
        class="text-sm text-muted"
      >
        <.icon name="hero-link-slash" class="size-4" />
        Your tags say Discogs release {@discogs_unlinked.external_id}; you unlinked it.
      </p>
      <.musicbrainz_conflict
        :if={@musicbrainz_conflict}
        conflict={@musicbrainz_conflict}
        current={@musicbrainz_link}
        can_edit={@can_edit}
      />
      <.musicbrainz_link
        :if={@musicbrainz_link}
        link={@musicbrainz_link}
        can_edit={@can_edit}
        ask
      />
      <.unlink_ask :if={@unlinking} unlinking={@unlinking} />
      <.musicbrainz_album_link
        :if={@musicbrainz_album && !@musicbrainz_link}
        link={@musicbrainz_album}
        release_id={@release.id}
        can_edit={@can_edit}
      />
      <.sources_differ :if={@differences != []} id="sources-differ" differences={@differences} />
      <details
        :if={
          !@discogs_link and @discogs_configured and @can_edit and
            (@discogs_master || @musicbrainz_album)
        }
        id="discogs-edition-details"
        class="panel"
      >
        <summary class="cursor-pointer text-sm font-medium">
          Know the exact edition (pressing)? Choose it on Discogs
        </summary>
        <div class="mt-3">
          <.edition_picker
            id="discogs-edition"
            source="discogs"
            release={@release}
            search={@edition_search}
          />
        </div>
      </details>
      <.edition_picker
        :if={
          !@discogs_link and @discogs_configured and @can_edit and !@discogs_master and
            !@musicbrainz_album
        }
        id="discogs-edition"
        source="discogs"
        release={@release}
        search={@edition_search}
      />
      <.album_choice
        :if={@album_choices != [] and @can_edit and @selected != :album}
        id="sources-album-choice"
        choices={@album_choices}
        release_id={@release.id}
      />
      <%!-- The album is what matters; the edition is for those who know it. --%>
      <details
        :if={
          !@musicbrainz_link and @musicbrainz_configured and @can_edit and
            ((@album_choices != [] or @musicbrainz_album) || @discogs_master)
        }
        id="musicbrainz-edition-details"
        class="panel"
      >
        <summary class="cursor-pointer text-sm font-medium">
          Know the exact edition (pressing)? Choose it on MusicBrainz
        </summary>
        <div class="mt-3">
          <.edition_picker
            id="musicbrainz-edition"
            source="musicbrainz"
            release={@release}
            search={@musicbrainz_search}
          />
        </div>
      </details>
      <.edition_picker
        :if={
          !@musicbrainz_link and @musicbrainz_configured and @can_edit and
            @album_choices == [] and !@musicbrainz_album and !@discogs_master
        }
        id="musicbrainz-edition"
        source="musicbrainz"
        release={@release}
        search={@musicbrainz_search}
      />
      <.empty
        :if={
          !@discogs_link and !@discogs_master and !@musicbrainz_link and !@musicbrainz_album and
            !@discogs_conflict and
            !@musicbrainz_conflict and
            !@uncatalogued_hint and !@release.uncatalogued_kind and !@uncatalogued_editing
        }
        id="release-sources-empty"
      >
        Not linked to Discogs or MusicBrainz yet.
      </.empty>
    </div>
    """
  end

  defp metadata_panel(assigns) do
    ~H"""
    <div id="release-panel-metadata" class={["space-y-4", @tab != :metadata && "hidden"]}>
      <.change_status :if={@progress} change={@progress} />
      <%= if @can_edit do %>
        <.grouping_suggestion
          :for={pair <- @grouping_suggestions}
          id={"grouping-suggestion-#{elem(pair.releases, 0).id}-#{elem(pair.releases, 1).id}"}
          pair={pair}
        />
        <.suggested_values
          :if={
            (@suggestions != [] or @track_suggestions != []) and
              @selected != :suggestions and not @writing
          }
          id="suggested"
          release={@release}
          suggestions={@suggestions}
          tracks={@track_suggestions}
          scope={@scope}
          preview={@previewing}
        />
      <% end %>
      <.release_values
        :if={@release.tracks != []}
        rows={@value_rows}
        release={@release}
        can_edit={@can_edit}
      />
      <.edition_details release={@release} />
      <.release_grouping
        release={@release}
        editions={@editions}
        choices={@same_album_choices}
        disagreements={@disagreements}
        can_edit={@can_edit}
      />
      <.empty
        :if={
          @release.tracks == [] and @suggestions == [] and @track_suggestions == [] and
            @grouping_suggestions == [] and @editions == [] and @disagreements == [] and
            not (@can_edit and @same_album_choices != [])
        }
        id="release-metadata-empty"
      >
        No metadata to show yet.
      </.empty>
    </div>
    """
  end
end
