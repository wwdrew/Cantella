defmodule CantellaWeb.Catalogue.ReleaseLive do
  use CantellaWeb, :live_view

  import CantellaWeb.CatalogueComponents
  import CantellaWeb.TaggingComponents
  import CantellaWeb.DiscogsComponents
  import CantellaWeb.SuggestionComponents
  import CantellaWeb.EditionComponents
  import CantellaWeb.MusicBrainzComponents
  import CantellaWeb.ArtworkComponents
  import CantellaWeb.UncataloguedComponents
  import CantellaWeb.RipComponents
  import CantellaWeb.ReplayGainComponents
  import CantellaWeb.ProvenanceComponents

  alias Cantella.{Authorization, Catalogue, Discogs, Editions, MusicBrainz, Renaming, Tagging}
  alias Cantella.Catalogue.{Grouping, Uncatalogued}
  alias Cantella.Repo
  alias Cantella.Tagging.{Locks, Move}
  alias Cantella.Library.FileType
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
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket}>
      <div class="flex flex-col gap-6 sm:flex-row sm:items-end">
        <.cover
          hash={@release.artwork_hash}
          alt={@release.title}
          file_types={@release.file_types}
          class="w-48 shrink-0 shadow-lg sm:w-56"
        />
        <div class="min-w-0 space-y-1">
          <p class="text-xs font-medium uppercase tracking-wider text-base-content/60">
            {if @release.compilation, do: "Compilation", else: "Release"}
          </p>
          <h1 class="text-2xl font-semibold leading-tight sm:text-3xl">{@release.title}</h1>
          <p class="text-base-content/80">
            <.link
              :if={@release.artist}
              navigate={~p"/artists/#{@release.artist.id}"}
              id="release-artist"
              class="font-medium hover:underline"
            >
              {@release.artist.name}
            </.link>
            <span :if={!@release.artist}>Unknown artist</span>
            <span :if={@release.date} class="text-base-content/60">· {@release.date}</span>
          </p>
          <p class="text-sm text-base-content/60">
            {ngettext("1 track", "%{count} tracks", length(@release.tracks))}
            <span :if={length(@discs) > 1}>· {length(@discs)} discs</span>
            · {Format.duration(total_length(@release.tracks))}
          </p>
          <.edition_details release={@release} />
          <p :if={@upgrade} id="release-upgrade" class="text-sm text-base-content/70">
            Held as {Cantella.Acquisition.Rules.quality_name(@upgrade.held)}, below the cutoff ({Cantella.Acquisition.Rules.quality_name(
              @upgrade.cutoff
            )}). <span :if={@upgrade.wanted} class="text-primary">An upgrade is Wanted.</span>
            <button
              :if={!@upgrade.wanted and Authorization.can?(@current_scope, :edit_library)}
              id="want-upgrade"
              phx-click="want-upgrade"
              class="link"
            >
              Want an upgrade
            </button>
          </p>
          <p
            :if={@collection_edition or @collection_others != []}
            id="your-discogs-note"
            class="text-sm text-base-content/70"
          >
            <.icon name="hero-circle-stack" class="size-4 align-text-bottom" />
            <.link navigate={~p"/your-discogs"} class="hover:underline">
              <span :if={@collection_edition} id="your-discogs-this-edition">
                In your Discogs collection{if @collection_media != [],
                  do: ": #{Enum.join(@collection_media, ", ")}"}.
              </span>
              <span :if={@collection_others != []} id="your-discogs-other-editions">
                You also own this on {Enum.join(@collection_others, ", ")}.
              </span>
            </.link>
          </p>
          <.link
            :if={Authorization.can?(@current_scope, :edit_library)}
            navigate={~p"/releases/#{@release.id}/edit"}
            id="edit-tags"
            class="btn btn-sm mt-2"
          >
            <.icon name="hero-pencil-square" class="size-4" /> Edit tags
          </.link>
          <.link
            :if={Authorization.can?(@current_scope, :edit_library)}
            navigate={~p"/releases/#{@release.id}/revert"}
            id="revert-tags"
            class="btn btn-sm btn-ghost mt-2"
          >
            <.icon name="hero-arrow-uturn-left" class="size-4" /> Revert…
          </.link>
          <.link
            :if={Authorization.can?(@current_scope, :edit_library)}
            navigate={~p"/releases/#{@release.id}/move"}
            id="move-tracks"
            class="btn btn-sm btn-ghost mt-2"
          >
            <.icon name="hero-arrows-right-left" class="size-4" /> Move tracks…
          </.link>
          <.link
            :if={Authorization.can?(@current_scope, :edit_library)}
            navigate={~p"/releases/#{@release.id}/rename"}
            id="rename-files"
            class="btn btn-sm btn-ghost mt-2"
          >
            <.icon name="hero-folder-arrow-down" class="size-4" /> Rename files…
          </.link>
          <.link
            :if={Authorization.can?(@current_scope, :edit_library)}
            navigate={~p"/releases/#{@release.id}/convert"}
            id="convert-release"
            class="btn btn-sm btn-ghost mt-2"
          >
            <.icon name="hero-arrow-path-rounded-square" class="size-4" /> Convert…
          </.link>
        </div>
      </div>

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
        class="text-sm text-base-content/60"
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

      <.grouping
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

      <p :if={@mismatched > 0} id="naming-note" class="text-sm text-base-content/60">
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
          <span class="text-base-content/70">
            · {copy.tracks} of {length(@release.tracks)} tracks
          </span>
          <span class="font-mono text-base-content/60" title={Enum.join(copy.folders, "\n")}>
            · {hd(copy.folders)}<span :if={length(copy.folders) > 1}> +{length(copy.folders) - 1}</span>
          </span>
        </li>
      </ul>

      <section :for={{disc, tracks} <- @discs} id={"disc-#{disc}"} class="space-y-1">
        <h2 :if={length(@discs) > 1} class="pt-2 text-sm font-semibold text-base-content/70">
          Disc {disc}
        </h2>
        <ol class="divide-y divide-base-300 rounded-box border border-base-300">
          <li
            :for={track <- tracks}
            id={"track-#{track.id}"}
            class="relative flex items-center gap-3 px-3 py-2 text-sm hover:bg-base-200/60 sm:px-4"
          >
            <span class="w-6 shrink-0 text-right tabular-nums text-base-content/50">
              {track.track_number}
            </span>
            <div class="min-w-0 flex-1">
              <.link
                :if={best = List.first(best_first(track.audio_files))}
                navigate={~p"/library/files/#{best.id}"}
                class="track-link block truncate after:absolute after:inset-0"
              >
                {track.title}
              </.link>
              <p :if={track.audio_files == []} class="truncate">{track.title}</p>
              <p
                :if={track.artist && track.artist_id != @release.artist_id}
                class="truncate text-xs text-base-content/60"
              >
                <.link
                  navigate={~p"/artists/#{track.artist.id}"}
                  class="relative z-10 hover:underline"
                >
                  {track.artist.name}
                </.link>
              </p>
            </div>
            <span
              :if={Catalogue.duplicate?(track)}
              class="badge badge-warning badge-sm"
              title="Held more than once in the same format and quality"
            >
              Duplicate
            </span>
            <span class="flex shrink-0 gap-1">
              <.link
                :for={file <- best_first(track.audio_files)}
                navigate={~p"/library/files/#{file.id}"}
                class={[
                  "relative z-10 badge badge-sm badge-ghost",
                  file.missing_since && "line-through opacity-60"
                ]}
                title={file.relative_path}
              >
                {Format.file_type(FileType.of(file))}
              </.link>
            </span>
            <span class="w-12 shrink-0 text-right tabular-nums text-base-content/60">
              {Format.duration(track.recording.length_ms)}
            </span>
          </li>
        </ol>
      </section>

      <section :if={@release.tracks != []} id="release-values" class="space-y-1">
        <div class="flex items-center gap-2 pt-2">
          <h2 class="text-sm font-semibold text-base-content/70">Values</h2>
          <span :if={Enum.all?(@value_rows, & &1.lock)} id="release-locked" class="badge badge-sm">
            <.icon name="hero-lock-closed" class="size-3" /> Locked
          </span>
          <button
            :if={Authorization.can?(@current_scope, :edit_library)}
            id={if Enum.all?(@value_rows, & &1.lock), do: "unlock-all", else: "lock-all"}
            type="button"
            phx-click={if Enum.all?(@value_rows, & &1.lock), do: "unlock-all", else: "lock-all"}
            class="btn btn-ghost btn-xs ml-auto"
          >
            {if Enum.all?(@value_rows, & &1.lock), do: "Unlock all", else: "Lock all"}
          </button>
        </div>
        <div class="rounded-box border border-base-300 px-4 py-1">
          <.values_table
            id="release-value"
            rows={@value_rows}
            release_id={@release.id}
            can_edit={Authorization.can?(@current_scope, :edit_library)}
          />
        </div>
      </section>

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

  attr :release, :map, required: true

  defp edition_details(assigns) do
    assigns =
      assign(assigns,
        details:
          for(
            {field, label} <- [
              label: "Label",
              catalog_number: "Catalogue number",
              barcode: "Barcode",
              media: "Media",
              country: "Country"
            ],
            value = Map.get(assigns.release, field),
            value != nil,
            do: {field, label, value}
          )
      )

    ~H"""
    <dl :if={@details != []} id="edition-details" class="flex flex-wrap gap-x-4 text-sm">
      <div :for={{field, label, value} <- @details} id={"edition-#{field}"} class="flex gap-1">
        <dt class="text-base-content/60">{label}</dt>
        <dd class="font-medium">{value}</dd>
      </div>
    </dl>
    """
  end

  attr :release, :map, required: true
  attr :editions, :list, required: true
  attr :choices, :list, required: true
  attr :disagreements, :list, required: true
  attr :can_edit, :boolean, required: true

  # Other editions in the library, choosing what's the same album, and
  # where tags and choices disagree.
  defp grouping(assigns) do
    ~H"""
    <section
      :if={@editions != [] or @disagreements != [] or (@can_edit and @choices != [])}
      id="release-group"
      class="space-y-2"
    >
      <div
        :for={d <- @disagreements}
        id={"grouping-disagreement-#{other(d, @release).id}"}
        class="alert alert-warning text-sm"
      >
        <.icon name="hero-exclamation-triangle" class="size-5" />
        <span>{disagreement_text(d, other(d, @release))}</span>
        <span :if={@can_edit} class="flex gap-1">
          <%= for {how, label} <- settle_options(d) do %>
            <button
              type="button"
              phx-click="settle"
              phx-value-other={other(d, @release).id}
              phx-value-how={how}
              class="btn btn-xs"
            >
              {label}
            </button>
          <% end %>
        </span>
      </div>

      <div :if={@editions != []} id="other-editions">
        <h2 class="mb-1 text-sm font-semibold">Other editions in your library</h2>
        <ul class="space-y-1 text-sm">
          <li :for={edition <- @editions} id={"other-edition-#{edition.id}"}>
            <.link navigate={~p"/releases/#{edition.id}"} class="hover:underline">
              {edition.title}
            </.link>
            <span class="text-base-content/60">· {edition_line(edition)}</span>
          </li>
        </ul>
        <button
          :if={@can_edit}
          type="button"
          id="not-same-album"
          phx-click="not-same-album"
          class="btn btn-xs btn-ghost mt-1"
        >
          Not the same album
        </button>
      </div>

      <.form
        :if={@can_edit and @choices != []}
        for={%{}}
        id="same-album-form"
        phx-submit="same-album"
        class="flex items-center gap-2 text-sm"
      >
        <label for="same-album-other" class="text-base-content/70">Same album as</label>
        <select id="same-album-other" name="other" class="select select-sm">
          <option value="">Choose a Release…</option>
          <option :for={choice <- @choices} value={choice.id}>
            {choice.title} · {edition_line(choice)}
          </option>
        </select>
        <button class="btn btn-sm">Group</button>
      </.form>
    </section>
    """
  end

  defp other(%{releases: {a, b}}, release), do: if(a.id == release.id, do: b, else: a)

  defp disagreement_text(%{reason: :tags_disagree}, other),
    do:
      "Your tags give this and #{other.title} (#{edition_line(other)}) one Discogs Master but different MusicBrainz release groups. Are they the same album?"

  defp disagreement_text(%{reason: :tags_say_apart}, other),
    do:
      "You said this is the same album as #{other.title} (#{edition_line(other)}), but their tags give different MusicBrainz release groups."

  defp disagreement_text(%{reason: :tags_say_same}, other),
    do:
      "You said this isn't the same album as #{other.title} (#{edition_line(other)}), but their tags say it is."

  defp settle_options(%{choice: nil}),
    do: [{"same", "Same album"}, {"apart", "Not the same album"}]

  defp settle_options(_), do: [{"keep", "Keep my choice"}, {"follow", "Follow the tags"}]

  # Shown while it's written and for an hour after.
  defp recent(nil), do: nil
  defp recent(%{status: status} = change) when status in [:pending, :running], do: change

  defp recent(change),
    do: if(DateTime.diff(DateTime.utc_now(), change.updated_at) < 3600, do: change)

  attr :change, :map, required: true

  # The latest Tag Change: live while it's written, then its outcome.
  defp change_status(assigns) do
    counts = Enum.frequencies_by(assigns.change.files, & &1.status)
    assigns = assign(assigns, :counts, counts)

    ~H"""
    <div
      id="tag-change-status"
      data-status={@change.status}
      class={[
        "alert text-sm",
        @change.status == :completed && (@counts[:unwritten] || 0) > 0 && "alert-warning",
        @change.status == :completed && (@counts[:unwritten] || 0) == 0 && "alert-success"
      ]}
    >
      <%= if @change.status in [:pending, :running] do %>
        <span class="loading loading-spinner loading-sm"></span>
        <span>
          Writing tags ({@change.summary}): {@counts[:written] || 0} of {(@counts[:written] || 0) +
            (@counts[:pending] || 0)} files…
        </span>
      <% else %>
        <%= if (@counts[:written] || 0) == 0 do %>
          <.icon name="hero-pause-circle" class="size-5" />
          <span>Edit kept ({@change.summary}), but not in any file yet. See below.</span>
        <% else %>
          <.icon name="hero-check-circle" class="size-5" />
          <.link
            id="undo-change"
            navigate={undo_path(@change)}
            class="btn btn-xs order-last"
          >
            Undo
          </.link>
          <span>
            Tags written ({@change.summary}): {ngettext("1 file", "%{count} files", @counts[:written])}<span :if={
              @counts[:unwritten]
            }>; {@counts[:unwritten]} not written yet, see below</span>.
          </span>
        <% end %>
      <% end %>
    </div>
    """
  end

  attr :rename, :map, required: true

  # The latest Rename: live while it runs, then its outcome. Counts are of
  # Audio Files; the other files that followed are mentioned after.
  defp rename_status(assigns) do
    counts =
      assigns.rename.files |> Enum.filter(& &1.audio_file_id) |> Enum.frequencies_by(& &1.status)

    assigns = assign(assigns, :counts, counts)

    ~H"""
    <div
      id="rename-status"
      data-status={@rename.status}
      class={[
        "alert text-sm",
        @rename.status == :interrupted && "alert-warning",
        @rename.status == :completed && "alert-success"
      ]}
    >
      <%= cond do %>
        <% @rename.status in [:pending, :running] -> %>
          <span class="loading loading-spinner loading-sm"></span>
          <span>
            Renaming files: {@counts[:renamed] || 0} of {(@counts[:renamed] || 0) +
              (@counts[:pending] || 0)}…
          </span>
        <% @rename.status == :interrupted -> %>
          <.icon name="hero-exclamation-triangle" class="size-5" />
          <.link navigate={~p"/renames/#{@rename.id}"} class="btn btn-xs order-last">See it</.link>
          <span>Renaming was interrupted part way ({@rename.summary}).</span>
        <% true -> %>
          <.icon name="hero-check-circle" class="size-5" />
          <.link
            :if={@rename.kind == :rename and (@counts[:renamed] || 0) > 0}
            id="undo-rename"
            navigate={~p"/renames/#{@rename.id}?undo=1"}
            class="btn btn-xs order-last"
          >
            Undo
          </.link>
          <.link navigate={~p"/renames/#{@rename.id}"} class="hover:underline">
            {rename_outcome(@rename)}
          </.link>
      <% end %>
    </div>
    """
  end

  defp rename_outcome(rename) do
    audio = Enum.filter(rename.files, & &1.audio_file_id)
    renamed = Enum.count(audio, &(&1.status == :renamed))
    others = Enum.count(rename.files, &(is_nil(&1.audio_file_id) and &1.status == :renamed))
    left = Enum.count(rename.files, &(&1.status in [:skipped, :failed]))

    [
      "#{if rename.kind == :undo, do: "Put back", else: "Renamed"} #{ngettext("1 file", "%{count} files", renamed)}",
      others > 0 && ", with #{ngettext("1 other file", "%{count} other files", others)}",
      left > 0 && "; #{ngettext("1 left where it was", "%{count} left where they were", left)}",
      "."
    ]
    |> Enum.filter(& &1)
    |> Enum.join()
  end

  # A Move's files may have left this Release, so it's undone from its own page.
  defp undo_path(%{kind: :move} = change), do: ~p"/tags/changes/#{change.id}?undo=1"

  defp undo_path(change),
    do: ~p"/releases/#{change.release_id}/revert?undo=#{change.id}"

  defp best_first(files), do: FileType.best_first(files)

  defp total_length(tracks) do
    tracks |> Enum.map(&(&1.recording.length_ms || 0)) |> Enum.sum()
  end
end
