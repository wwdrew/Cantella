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

  alias Cantella.{Authorization, Catalogue, Discogs, Editions, MusicBrainz, Renaming, Tagging}
  alias Cantella.Catalogue.{Grouping, Uncatalogued}
  alias Cantella.Repo
  alias Cantella.Tagging.{Locks, Move}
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

        {:ok, socket |> assign(:page_title, release.title) |> load(release)}

      {:error, _} ->
        {:ok,
         socket
         |> put_flash(:error, "That Release isn't in the catalogue.")
         |> push_navigate(to: ~p"/releases")}
    end
  end

  @impl true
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

  def handle_event("rip-verify-now", _params, socket) do
    if Authorization.can?(socket.assigns.current_scope, :edit_library) do
      {:ok, _} = Cantella.RipLogs.queue_verify(socket.assigns.release.id, force: true)
      {:noreply, put_flash(socket, :info, "Checking this Release's files against its rip logs.")}
    else
      {:noreply, socket}
    end
  end

  def handle_event("rip-read-again", _params, socket) do
    if Authorization.can?(socket.assigns.current_scope, :edit_library) do
      {:ok, _} = Cantella.RipLogs.queue_check(socket.assigns.release.id)
      {:noreply, put_flash(socket, :info, "Reading this Release's rip logs again.")}
    else
      {:noreply, socket}
    end
  end

  def handle_event("suggestions-" <> _ = event, params, socket) do
    case handle_suggestion_event(event, params, socket.assigns.current_scope) do
      {:navigate, path} -> {:noreply, push_navigate(socket, to: path)}
      {kind, message} -> {:noreply, socket |> put_flash(kind, message) |> load_discogs()}
    end
  end

  def handle_event("discogs-" <> _ = event, params, socket) do
    {kind, message} = handle_discogs_event(event, params, socket.assigns.current_scope)
    {:noreply, socket |> put_flash(kind, message) |> load_discogs()}
  end

  def handle_event("musicbrainz-" <> _ = event, params, socket) do
    {kind, message} = handle_musicbrainz_event(event, params, socket.assigns.current_scope)
    {:noreply, socket |> put_flash(kind, message) |> load_discogs()}
  end

  def handle_event("uncatalogued-edit", params, socket) do
    hint =
      if params["kind"] not in [nil, ""],
        do: {params["kind"], ""},
        else: socket.assigns.uncatalogued_hint

    {:noreply, assign(socket, uncatalogued_editing: true, uncatalogued_hint: hint)}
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

  def handle_event("keep-lock", %{"lock" => id}, socket),
    do: lock_event(socket, &Locks.keep_new(&1, id))

  def handle_event("edition-" <> _ = event, params, socket) do
    {kind, message} = handle_edition_event(event, params, socket.assigns.current_scope)
    {:noreply, socket |> put_flash(kind, message) |> load_discogs()}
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

  @impl true
  def handle_info({:discogs, :changed}, socket), do: {:noreply, load_discogs(socket)}
  def handle_info({:musicbrainz, :changed}, socket), do: {:noreply, load_discogs(socket)}
  def handle_info({:acoustid, :changed}, socket), do: {:noreply, load_discogs(socket)}
  def handle_info({:artwork, :changed}, socket), do: {:noreply, load_artwork(socket)}

  def handle_info({:rip_logs, :changed}, socket), do: {:noreply, load_rips(socket)}

  def handle_info({:replaygain, :changed}, socket),
    do:
      {:noreply,
       assign(socket, :replaygain, Cantella.ReplayGain.compared(socket.assigns.release.id))}

  def handle_info({:release_groups, :changed}, socket),
    do: {:noreply, socket |> load_grouping() |> load_discogs()}

  # A Rename moves files, which changes the Copies' folders.
  def handle_info({:rename, _rename}, socket) do
    case Catalogue.get_release(socket.assigns.current_scope, socket.assigns.release.id) do
      {:ok, release} -> {:noreply, load(socket, release)}
      {:error, _} -> {:noreply, socket}
    end
  end

  # Tags being written change the files, and then the catalogue.
  def handle_info({:tag_change, change}, socket) do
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

  defp load(socket, release) do
    socket
    |> assign(:release, release)
    |> assign(:copies, Catalogue.copies(release))
    |> assign(:discs, Enum.group_by(release.tracks, & &1.disc_number) |> Enum.sort())
    |> assign(:change, recent(Tagging.latest_change(release.id)))
    |> assign(:value_rows, value_rows(release))
    |> assign(:unwritten, Tagging.unwritten(release_id: release.id))
    |> assign(:rename, recent(Renaming.latest(release.id)))
    |> assign(:mismatched, Renaming.mismatched(release))
    |> load_rips()
    |> assign(:replaygain, Cantella.ReplayGain.compared(release.id))
    |> load_grouping()
    |> load_discogs()
    |> load_artwork()
    |> load_collection()
    |> assign(:uncatalogued_hint, Uncatalogued.hint(release))
    |> assign(:uncatalogued_editing, false)
    |> load_upgrade()
  end

  defp lock_field(name), do: Enum.find(Locks.release_fields(), &(to_string(&1) == name))

  defp lock_event(socket, fun) do
    case fun.(socket.assigns.current_scope) do
      :ok -> {:noreply, assign(socket, :value_rows, value_rows(socket.assigns.release))}
      _ -> {:noreply, put_flash(socket, :error, "That can't be locked.")}
    end
  end

  # Each field as the files hold it, where it came from, and its lock (#150).
  defp value_rows(release) do
    values = Tagging.release_values(release)
    locks = Locks.for_release(release.id).release

    provenance =
      for(track <- release.tracks, file <- track.audio_files, !file.missing_since, do: file.id)
      |> Tagging.Provenance.for_files()
      |> Tagging.Provenance.latest()

    for field <- Locks.release_fields() do
      %{value: value, variants: variants} = values[field]
      lock = locks[field]
      now = Locks.shown(field, values[field])

      %{
        field: field,
        value: Tagging.shown(field, value),
        mixed: length(variants) > 1,
        entry: provenance[to_string(field)],
        lock: lock,
        changed: if(lock && lock.value != now, do: now)
      }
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
      collection_edition: Enum.any?(rows, &(&1.status == :edition)),
      collection_media: media.(:edition),
      collection_others: media.(:album)
    )
  end

  defp load_artwork(socket),
    do: assign(socket, :artwork, Cantella.Artwork.for_release(socket.assigns.release.id))

  # The Release may be gone, merged into another a moment ago.
  defp load_grouping(socket) do
    case Repo.get(Cantella.Catalogue.Release, socket.assigns.release.id) do
      nil -> assign(socket, editions: [], same_album_choices: [], disagreements: [])
      release -> load_grouping(socket, release)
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
      disagreements: Grouping.disagreements(release.id)
    )
  end

  defp load_discogs(socket) do
    id = socket.assigns.release.id

    assign(socket,
      discogs_configured: Discogs.configured?(),
      discogs_link: Discogs.linked("release", id),
      discogs_conflict: Discogs.conflict("release", id),
      discogs_unlinked: Discogs.unlinked_tag_id(id),
      edition_search: Editions.search_for(id, "discogs"),
      musicbrainz_configured: MusicBrainz.configured?(),
      musicbrainz_link: MusicBrainz.linked("release", id),
      musicbrainz_conflict: MusicBrainz.conflict("release", id),
      musicbrainz_search: Editions.search_for(id, "musicbrainz"),
      suggestions:
        case Repo.get(Cantella.Catalogue.Release, id) do
          nil -> []
          release -> Cantella.Suggestions.for_release(release)
        end,
      track_suggestions:
        case Repo.get(Cantella.Catalogue.Release, id) do
          nil -> []
          release -> Cantella.Suggestions.tracks_for_release(release)
        end,
      grouping_suggestions:
        Enum.filter(Cantella.Suggestions.grouping(), fn %{releases: {a, b}} ->
          id in [a.id, b.id]
        end)
    )
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
      <.release_header
        release={@release}
        discs={@discs}
        upgrade={@upgrade}
        collection_edition={@collection_edition}
        collection_media={@collection_media}
        collection_others={@collection_others}
        can_edit={Authorization.can?(@current_scope, :edit_library)}
      />

      <.uncatalogued
        release={@release}
        hint={@uncatalogued_hint}
        editing={@uncatalogued_editing}
        can_edit={Authorization.can?(@current_scope, :edit_library)}
      />
      <button
        :if={
          Authorization.can?(@current_scope, :edit_library) and !@release.uncatalogued_kind and
            !@uncatalogued_editing and !@uncatalogued_hint
        }
        id="uncatalogued-mark"
        phx-click="uncatalogued-edit"
        class="btn btn-xs btn-ghost self-start"
      >
        Mark as uncatalogued…
      </button>

      <.discogs_conflict
        :if={@discogs_conflict}
        conflict={@discogs_conflict}
        current={@discogs_link}
        can_edit={Authorization.can?(@current_scope, :edit_library)}
      />
      <.discogs_link
        :if={@discogs_link}
        link={@discogs_link}
        can_edit={Authorization.can?(@current_scope, :edit_library)}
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
        can_edit={Authorization.can?(@current_scope, :edit_library)}
      />
      <.musicbrainz_link
        :if={@musicbrainz_link}
        link={@musicbrainz_link}
        can_edit={Authorization.can?(@current_scope, :edit_library)}
      />
      <.artwork_status
        :if={
          @artwork &&
            (@artwork.problems != [] or @artwork.warnings != [] or @artwork.kept or
               @artwork.check.extras != [])
        }
        id="release-artwork"
        row={@artwork}
        title={false}
        can_edit={Authorization.can?(@current_scope, :edit_library)}
      />
      <%= if Authorization.can?(@current_scope, :edit_library) do %>
        <.grouping_suggestion
          :for={pair <- @grouping_suggestions}
          id={"grouping-suggestion-#{elem(pair.releases, 0).id}-#{elem(pair.releases, 1).id}"}
          pair={pair}
        />
        <.suggested_values
          :if={@suggestions != [] or @track_suggestions != []}
          id="suggested"
          release={@release}
          suggestions={@suggestions}
          tracks={@track_suggestions}
        />
      <% end %>
      <.edition_picker
        :if={
          !@discogs_link and @discogs_configured and
            Authorization.can?(@current_scope, :edit_library)
        }
        id="discogs-edition"
        source="discogs"
        release={@release}
        search={@edition_search}
      />
      <.edition_picker
        :if={
          !@musicbrainz_link and @musicbrainz_configured and
            Authorization.can?(@current_scope, :edit_library)
        }
        id="musicbrainz-edition"
        source="musicbrainz"
        release={@release}
        search={@musicbrainz_search}
      />

      <.release_grouping
        release={@release}
        editions={@editions}
        choices={@same_album_choices}
        disagreements={@disagreements}
        can_edit={Authorization.can?(@current_scope, :edit_library)}
      />

      <.change_status :if={@change} change={@change} />
      <.rename_status :if={@rename} rename={@rename} />
      <.unwritten_changes
        id="unwritten-changes"
        unwritten={@unwritten}
        can_edit={Authorization.can?(@current_scope, :edit_library)}
      />

      <p :if={@mismatched > 0} id="naming-note" class="text-sm text-muted">
        <.icon name="hero-document-text" class="size-4" />
        {ngettext(
          "1 file name doesn't match your Naming Pattern",
          "%{count} file names don't match your Naming Pattern",
          @mismatched
        )}
        <.link
          :if={Authorization.can?(@current_scope, :edit_library)}
          navigate={~p"/releases/#{@release.id}/rename"}
          class="link"
        >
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
            · {hd(copy.folders)}<span :if={length(copy.folders) > 1}> +{length(copy.folders) - 1}</span>
          </span>
        </li>
      </ul>

      <.discs discs={@discs} release={@release} />

      <.release_values
        :if={@release.tracks != []}
        rows={@value_rows}
        release={@release}
        can_edit={Authorization.can?(@current_scope, :edit_library)}
      />

      <.replaygain
        :if={@replaygain != []}
        sets={@replaygain}
        can_edit={Authorization.can?(@current_scope, :edit_library)}
      />

      <.rip_summary
        :if={@rip_logs != []}
        logs={@rip_logs}
        verifications={@rip_verifications}
        lookups={@rip_lookups}
        can_edit={Authorization.can?(@current_scope, :edit_library)}
      />
    </Layouts.app>
    """
  end

  # Shown while it's written and for an hour after.
  defp recent(nil), do: nil
  defp recent(%{status: status} = change) when status in [:pending, :running], do: change

  defp recent(change),
    do: if(DateTime.diff(DateTime.utc_now(), change.updated_at) < 3600, do: change)
end
