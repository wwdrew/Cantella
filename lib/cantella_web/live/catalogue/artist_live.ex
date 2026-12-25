defmodule CantellaWeb.Catalogue.ArtistLive do
  @moduledoc """
  An Artist (#169): a hero with their portrait, how many of their studio
  albums you hold, and where they're linked; then tabs for your albums,
  their whole Discography (what you're missing in grey), related artists,
  and the sources they're linked to. Anything needing a choice sits above
  the tabs.
  """
  use CantellaWeb, :live_view

  import CantellaWeb.CatalogueComponents
  import CantellaWeb.DiscogsComponents
  import CantellaWeb.IssuesComponents

  alias Cantella.{Authorization, Catalogue, Discogs}
  alias Cantella.Acquisition.{ArtistSetting, Rules, Wanting}
  alias Cantella.Catalogue.ArtistMerge

  import CantellaWeb.BoxSetComponents

  on_mount {CantellaWeb.UserAuth, {:require, :view_library}}

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    case Catalogue.get_artist(socket.assigns.current_scope, id) do
      {:ok, %{releases: []} = result} ->
        case Cantella.ArtistProfiles.main_artist_of(result.artist) do
          nil -> {:ok, open_page(socket, result)}
          main_id -> {:ok, push_navigate(socket, to: ~p"/artists/#{main_id}")}
        end

      {:ok, result} ->
        {:ok, open_page(socket, result)}

      {:error, _} ->
        {:ok,
         socket
         |> put_flash(:error, "That Artist isn't in the catalogue.")
         |> push_navigate(to: ~p"/artists")}
    end
  end

  defp open_page(socket, result) do
    if connected?(socket) do
      Cantella.Tagging.subscribe_artist(result.artist.id)
      Cantella.Catalogue.Grouping.subscribe()
      Discogs.subscribe()
      Cantella.MusicBrainz.subscribe()
      Cantella.Acquisition.subscribe()
      Cantella.ArtistProfiles.subscribe()
    end

    socket
    |> assign(:can_edit, Authorization.can?(socket.assigns.current_scope, :edit_library))
    |> assign(
      :can_search,
      Authorization.can?(socket.assigns.current_scope, :edit_library) and
        Cantella.Acquisition.configured?()
    )
    |> assign(result)
    |> assign(:tab, :albums)
    |> assign(merge: nil, merge_error: nil)
    |> assign(selecting: false, selected: MapSet.new())
    |> assign(:split, Cantella.Catalogue.Collaborations.split_of(result.artist.id))
    |> assign(:profile, Cantella.ArtistProfiles.get(result.artist.id))
    |> put_title()
    |> load_boxes()
    |> load_discogs()
    |> load_acquisition()
    |> load_related()
    |> assign(:issues, nil)
  end

  # An artist is listed under the name on the albums; their own page leads
  # with the name MusicBrainz uses for them now, when it differs.
  defp shown_name(artist, profile), do: (profile && profile.facts["now"]) || artist.name

  defp put_title(socket),
    do:
      assign(
        socket,
        :page_title,
        shown_name(socket.assigns.artist, socket.assigns.profile)
      )

  # Boxed albums are shown inside their box, not among the albums.
  defp aliases(%{facts: %{"aliases" => aliases}}) when is_list(aliases), do: aliases
  defp aliases(_profile), do: []

  defp load_boxes(socket) do
    id = socket.assigns.artist.id
    boxes = Cantella.BoxSets.for_artist(id)

    suggestions =
      Enum.filter(Cantella.BoxSets.suggestions(), &(&1.artist_id == id))

    {:ok, result} = Catalogue.get_artist(socket.assigns.current_scope, id)

    releases = Enum.reject(result.releases, & &1.box_set_id)

    states = Cantella.Severity.Releases.cover_states(socket.assigns.current_scope)

    assign(socket,
      boxes: boxes,
      box_suggestions: suggestions,
      releases: releases,
      states: states,
      credits:
        Cantella.Catalogue.Credits.other_names(
          Enum.map(releases, & &1.id),
          socket.assigns.artist.name,
          aliases(socket.assigns[:profile])
        )
    )
  end

  @tabs [
    albums: "Albums",
    issues: "Issues",
    discography: "Discography",
    related: "Related",
    sources: "Sources"
  ]

  @impl true
  def handle_params(params, _uri, socket) do
    tab = Enum.find(Keyword.keys(@tabs), :albums, &(Atom.to_string(&1) == params["tab"]))

    # Looked for only when Issues opens (slow for a big catalogue), and
    # again each time, so fixes made elsewhere show.
    socket =
      if tab == :issues and socket.assigns.tab != :issues,
        do: load_issues(socket),
        else: socket

    {:noreply, assign(socket, :tab, tab)}
  end

  # What needs fixing across their Releases, worked out after the tab shows.
  defp load_issues(socket) do
    if connected?(socket) do
      scope = socket.assigns.current_scope
      artist_id = socket.assigns.artist.id

      # Earlier results stay up while looking again.
      socket
      |> assign(
        :issues,
        if(is_list(socket.assigns.issues), do: socket.assigns.issues, else: :loading)
      )
      |> start_async(:issues, fn ->
        Cantella.Issues.by_release(scope, Cantella.Issues.artist_release_ids(artist_id))
      end)
    else
      socket
    end
  end

  @impl true
  def handle_async(:issues, {:ok, {:ok, issues}}, socket),
    do: {:noreply, assign(socket, :issues, issues)}

  def handle_async(:issues, _failed, socket), do: {:noreply, assign(socket, :issues, :failed)}

  # Artists the sources relate to this one, not in the library (#156).
  defp load_related(socket) do
    id = socket.assigns.artist.id
    {:ok, related} = Cantella.Discover.related(socket.assigns.current_scope)

    assign(
      socket,
      :related,
      for(
        r <- related,
        reasons = Enum.filter(r.reasons, &(&1.artist.id == id)),
        reasons != [],
        do: %{r | reasons: reasons}
      )
    )
  end

  # The conflict, if any, and the details it lacks asked for (Editors only).
  defp find_discogs_conflict(socket) do
    with %{} = row <- Cantella.LinkConflicts.for_artist(socket.assigns.artist, "discogs") do
      Cantella.LinkConflicts.request_details(socket.assigns.current_scope, "discogs", [row])
      row
    end
  end

  defp load_discogs(socket) do
    id = socket.assigns.artist.id

    assign(socket,
      musicbrainz_link: Cantella.MusicBrainz.linked("artist", id),
      discogs_configured: Discogs.configured?(),
      discogs_link: Discogs.linked("artist", id),
      discogs_conflict: find_discogs_conflict(socket),
      discogs_search: Discogs.search_for(id),
      checklist:
        Cantella.Discogs.Checklist.checklist(
          socket.assigns.current_scope,
          id,
          socket.assigns.releases
        )
    )
  end

  # What of this Artist's is Wanted, and their own Download Rules (#121).
  defp load_acquisition(%{assigns: %{can_search: false}} = socket),
    do: assign(socket, wanted: %{}, acquisition: nil)

  defp load_acquisition(socket) do
    id = socket.assigns.artist.id
    {:ok, roots} = Cantella.Library.list_storage_roots(socket.assigns.current_scope)

    assign(socket,
      wanted: Wanting.for_artist(id),
      acquisition: %{
        setting: Wanting.setting(id),
        quality: Rules.list(:quality),
        release: Rules.list(:release),
        metadata: Rules.list(:metadata),
        roots: Enum.filter(roots, &Cantella.Acquisition.Import.writable?/1)
      }
    )
  end

  @impl true
  def handle_event(event, %{"folder" => folder}, socket)
      when event in ["box-confirm", "box-dismiss"] do
    {kind, message, box_page} =
      CantellaWeb.BoxSetComponents.answer(event, socket.assigns.current_scope, folder)

    socket = put_flash(socket, kind, message)

    {:noreply, if(box_page, do: push_navigate(socket, to: box_page), else: load_boxes(socket))}
  end

  def handle_event("dg-select-mode", _params, socket),
    do: {:noreply, assign(socket, selecting: !socket.assigns.selecting, selected: MapSet.new())}

  def handle_event("dg-select", %{"key" => key}, socket) do
    selected = socket.assigns.selected

    selected =
      if MapSet.member?(selected, key),
        do: MapSet.delete(selected, key),
        else: MapSet.put(selected, key)

    {:noreply, assign(socket, :selected, selected)}
  end

  def handle_event("dg-select-clear", _params, socket),
    do: {:noreply, assign(socket, :selected, MapSet.new())}

  def handle_event("dg-bulk", %{"action" => action}, socket) do
    entries = selected_entries(socket)
    scope = socket.assigns.current_scope

    count =
      Enum.count(entries, fn entry -> bulk(action, entry, scope, socket.assigns) end)

    {:noreply,
     socket
     |> assign(:selected, MapSet.new())
     |> put_flash(:info, bulk_message(action, count))
     |> load_discogs()
     |> load_acquisition()}
  end

  def handle_event("acq-want", params, socket) do
    attrs = %{
      artist_id: socket.assigns.artist.id,
      source: if(params["type"] == "release-group", do: "musicbrainz", else: "discogs"),
      item_type: params["type"],
      item_id: params["id"],
      title: params["title"],
      year: year(params["year"]),
      edition_type: params["edition_type"],
      edition_id: params["edition_id"],
      edition_title: params["edition_title"]
    }

    {:ok, wanted} = Wanting.want(socket.assigns.current_scope, attrs)

    {:noreply,
     socket |> put_flash(:info, "Wanted: searching for #{wanted.title}.") |> load_acquisition()}
  end

  def handle_event("refresh-profile", _params, %{assigns: %{can_edit: true}} = socket) do
    id = socket.assigns.artist.id
    Oban.insert(Cantella.ArtistProfiles.Worker.new(%{"artist_id" => id}))

    {:noreply,
     put_flash(socket, :info, "Looking for a photo and a summary. They'll appear here shortly.")}
  end

  def handle_event("unsplit", _params, socket) do
    :ok =
      Cantella.Catalogue.Collaborations.unsplit(
        socket.assigns.current_scope,
        socket.assigns.artist.id
      )

    {:noreply,
     socket
     |> assign(:split, Cantella.Catalogue.Collaborations.split_of(socket.assigns.artist.id))
     |> put_flash(:info, "#{socket.assigns.artist.name} is one artist again.")}
  end

  def handle_event("remove-artist", _params, socket) do
    case Cantella.Acquisition.AddArtist.remove(
           socket.assigns.current_scope,
           socket.assigns.artist
         ) do
      :ok ->
        {:noreply,
         socket
         |> put_flash(:info, "Removed #{socket.assigns.artist.name}.")
         |> push_navigate(to: ~p"/artists")}

      {:error, message} when is_binary(message) ->
        {:noreply, put_flash(socket, :error, message)}
    end
  end

  def handle_event("acq-unwant", %{"wanted" => id}, socket) do
    :ok = Wanting.unwant(socket.assigns.current_scope, id)
    {:noreply, socket |> put_flash(:info, "No longer Wanted.") |> load_acquisition()}
  end

  def handle_event("acq-setting", %{"acquisition" => attrs}, socket) do
    case Wanting.set_artist(socket.assigns.current_scope, socket.assigns.artist.id, attrs) do
      :ok -> {:noreply, socket |> put_flash(:info, "Saved.") |> load_acquisition()}
      _ -> {:noreply, put_flash(socket, :error, "That couldn't be saved.")}
    end
  end

  def handle_event("discogs-" <> _ = event, params, socket) do
    {kind, message} = EventHandlers.Discogs.handle(event, params, socket.assigns.current_scope)
    {:noreply, socket |> put_flash(kind, message) |> load_discogs()}
  end

  def handle_event("open-merge", _params, socket),
    do: {:noreply, assign(socket, merge: %{name: "", other: nil}, merge_error: nil)}

  def handle_event("cancel-merge", _params, socket),
    do: {:noreply, assign(socket, merge: nil, merge_error: nil)}

  def handle_event("find-merge", %{"name" => name}, socket) do
    case ArtistMerge.find_other(name, socket.assigns.artist) do
      {:ok, other} ->
        {:noreply,
         assign(socket,
           merge: %{name: name, other: other, moves: ArtistMerge.preview(other)},
           merge_error: nil
         )}

      :error ->
        {:noreply,
         assign(socket,
           merge: %{name: name, other: nil},
           merge_error: "No other artist is called that."
         )}
    end
  end

  def handle_event("do-merge", _params, %{assigns: %{merge: %{other: other}}} = socket)
      when not is_nil(other) do
    case ArtistMerge.merge(socket.assigns.current_scope, socket.assigns.artist.id, other.id) do
      {:ok, _} ->
        {:noreply,
         socket
         |> put_flash(:info, "Merged #{other.name} into #{socket.assigns.artist.name}.")
         |> push_navigate(to: ~p"/artists/#{socket.assigns.artist.id}")}

      {:error, :different_people} ->
        {:noreply,
         assign(socket,
           merge_error:
             "MusicBrainz knows these as two different artists, so Cantella won't join them."
         )}

      {:error, _} ->
        {:noreply, assign(socket, merge_error: "That didn't work.")}
    end
  end

  defp selected_entries(%{assigns: %{checklist: nil}}), do: []

  defp selected_entries(%{assigns: %{checklist: checklist, selected: selected}}) do
    checklist.sections
    |> Enum.flat_map(&elem(&1, 1))
    |> Enum.filter(&MapSet.member?(selected, entry_key(&1)))
  end

  # One action on one selected entry; true when it applied.
  defp bulk("want", %{owned: []} = entry, scope, %{can_search: true} = assigns) do
    if Wanting.entry_wanted(assigns.wanted, entry) do
      false
    else
      item = entry.item

      {:ok, _} =
        Wanting.want(scope, %{
          artist_id: assigns.artist.id,
          source: if(item.item_type == "release-group", do: "musicbrainz", else: "discogs"),
          item_type: item.item_type,
          item_id: item.discogs_id,
          title: item.title,
          year: item.year
        })

      true
    end
  end

  defp bulk("unwant", entry, scope, %{can_search: true} = assigns) do
    case Wanting.entry_wanted(assigns.wanted, entry) do
      nil -> false
      wanted -> Wanting.unwant(scope, wanted.id) == :ok
    end
  end

  defp bulk(action, %{owned: []} = entry, scope, _assigns) when action in ["skip", "unskip"] do
    item = entry.item

    match?(
      {:info, _},
      EventHandlers.Discogs.handle(
        "discogs-not-interested",
        %{
          "type" => item.item_type,
          "id" => item.discogs_id,
          "skip" => to_string(action == "skip")
        },
        scope
      )
    )
  end

  defp bulk("editions-" <> value, %{item: %{item_type: type}} = entry, scope, _assigns)
       when type in ["master", "release-group"] and value in ["on", "off", "inherit"] do
    match?(
      {:info, _},
      EventHandlers.Discogs.handle(
        "discogs-completionist",
        %{"level" => "master", "subject" => entry.item.discogs_id, "choice" => value},
        scope
      )
    )
  end

  defp bulk(_action, _entry, _scope, _assigns), do: false

  defp bulk_message(_action, 0), do: "Nothing to change in that selection."

  defp bulk_message(action, count) do
    what = ngettext("1 album", "%{count} albums", count)

    case action do
      "want" -> "Wanted: searching for #{what}."
      "unwant" -> "No longer Wanted: #{what}."
      "skip" -> "Not interested in #{what}."
      "unskip" -> "Counting #{what} again."
      _ -> "Every-edition setting saved for #{what}."
    end
  end

  @impl true
  # A fix made in one of the Issues lists: look again, so the others agree.
  def handle_info(:issues_changed, socket), do: {:noreply, load_issues(socket)}

  def handle_info({:discogs, :changed}, socket), do: {:noreply, load_discogs(socket)}
  def handle_info({:musicbrainz, :changed}, socket), do: {:noreply, load_discogs(socket)}
  def handle_info({:acquisition, :changed}, socket), do: {:noreply, load_acquisition(socket)}

  def handle_info({:artist_profiles, :changed}, socket),
    do:
      {:noreply, assign(socket, :profile, Cantella.ArtistProfiles.get(socket.assigns.artist.id))}

  def handle_info({:release_groups, :changed}, socket) do
    case Catalogue.get_artist(socket.assigns.current_scope, socket.assigns.artist.id) do
      {:ok, result} -> {:noreply, socket |> assign(result) |> load_boxes() |> load_discogs()}
      {:error, _} -> {:noreply, socket}
    end
  end

  # An Artist edit renames this Artist in place, or merges it into one
  # that already had the new name.
  def handle_info({:tag_change, change}, socket) do
    case Catalogue.get_artist(socket.assigns.current_scope, socket.assigns.artist.id) do
      {:ok, result} ->
        {:noreply,
         socket
         |> assign(result)
         |> put_title()
         |> load_boxes()
         |> load_discogs()}

      {:error, _} ->
        name = change.details["name"]

        merged = Catalogue.artist_named(name)

        {:noreply,
         push_navigate(socket, to: if(merged, do: ~p"/artists/#{merged.id}", else: ~p"/artists"))}
    end
  end

  @impl true
  def render(assigns) do
    assigns =
      assign(assigns,
        tabs: @tabs,
        hero: Enum.find_value(Enum.reverse(assigns.releases), & &1.artwork_hash),
        score: assigns.checklist && Cantella.Discover.album_score(assigns.checklist),
        years: years(assigns.releases)
      )

    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
      <.artist_header
        hero={@hero}
        title={shown_name(@artist, @profile)}
        aliases={(@profile && @profile.facts["aliases"]) || []}
        photo={@profile && @profile.photo_hash}
        artist={@artist}
        score={@score}
        releases={@releases}
        appears_on={@appears_on}
        years={@years}
        checklist={@checklist}
        discogs_link={@discogs_link}
        musicbrainz_link={@musicbrainz_link}
        can_edit={@can_edit}
        split={@split}
      />

      <.merge_panel :if={@can_edit and @merge} merge={@merge} error={@merge_error} artist={@artist} />
      <.about profile={@profile} can_edit={@can_edit} artist={@artist} scope={@current_scope} />

      <.split_notice split={@split} can_edit={@can_edit} artist={@artist} />

      <.discogs_artist_conflict
        :if={@discogs_conflict}
        conflict={@discogs_conflict}
        current={@discogs_link}
        can_edit={@can_edit}
      />
      <.candidate_picker
        :if={
          !@discogs_link and @can_edit and @discogs_configured and
            (@discogs_search != nil or @releases != [])
        }
        id="discogs-candidates"
        artist={@artist}
        release_count={length(@releases)}
        search={@discogs_search}
      />

      <.tabs>
        <:tab
          :for={{tab, label} <- @tabs}
          :if={tab != :related or @related != []}
          id={"artist-tab-#{tab}"}
          patch={
            if tab == :albums,
              do: ~p"/artists/#{@artist.id}",
              else: ~p"/artists/#{@artist.id}?tab=#{tab}"
          }
          active={@tab == tab}
          count={tab_count(tab, assigns)}
        >
          {label}
        </:tab>
      </.tabs>

      <.albums_tab
        tab={@tab}
        box_suggestions={@box_suggestions}
        can_edit={@can_edit}
        releases={@releases}
        credits={@credits}
        appears_on={@appears_on}
        boxes={@boxes}
        checklist={@checklist}
        artist={@artist}
        states={@states}
      />

      <.issues_tab tab={@tab} current_scope={@current_scope} artist={@artist} issues={@issues} />

      <.discography_tab
        tab={@tab}
        acquisition={@acquisition}
        checklist={@checklist}
        artist={@artist}
        can_edit={@can_edit}
        can_search={@can_search}
        wanted={@wanted}
        selecting={@selecting}
        selected={@selected}
      />

      <.related_tab tab={@tab} related={@related} />

      <.sources_tab
        tab={@tab}
        discogs_link={@discogs_link}
        can_edit={@can_edit}
        musicbrainz_link={@musicbrainz_link}
      />
    </Layouts.app>
    """
  end

  defp split?(split), do: split != nil and split.status == :split

  defp split_source("tags"), do: "from the files' tags"
  defp split_source("musicbrainz"), do: "as MusicBrainz names them"
  defp split_source(_user), do: "split by hand"

  # What the tabs count: missing albums on the Discography, related artists.
  defp tab_count(:discography, %{score: %{owned: owned, total: total}}), do: total - owned
  defp tab_count(:related, %{related: related}), do: length(related)

  defp tab_count(:issues, %{issues: issues}) when is_list(issues),
    do: Cantella.Issues.total(issues)

  defp tab_count(_tab, _assigns), do: nil

  defp years(releases) do
    case releases
         |> Enum.map(& &1.year)
         |> Enum.reject(&is_nil/1)
         |> Enum.min_max(fn -> nil end) do
      nil -> nil
      {same, same} -> "#{same}"
      {first, last} -> "#{first}–#{last}"
    end
  end

  defp related_reason(%{relation: "similar", sources: sources}),
    do: "Similar · #{Enum.map_join(sources, ", ", &Cantella.Editions.source_name/1)}"

  defp related_reason(%{relation: "member"}), do: "Member"
  defp related_reason(%{relation: "member_of"}), do: "Their group"
  defp related_reason(%{relation: "alias"}), do: "Another name"
  defp related_reason(%{relation: "subgroup"}), do: "Related group"
  defp related_reason(%{relation: "collaborator"}), do: "Collaborator"

  defp year(text) do
    case Integer.parse(to_string(text)) do
      {year, ""} -> year
      _ -> nil
    end
  end

  attr :acquisition, :map, required: true

  defp artist_acquisition(assigns) do
    ~H"""
    <.form
      for={%{}}
      as={:acquisition}
      id="artist-acquisition"
      phx-change="acq-setting"
      class="flex flex-wrap items-center gap-x-4 gap-y-2 text-sm"
    >
      <label class="flex items-center gap-2">
        Wanted
        <select
          name="acquisition[wanted_mode]"
          id="acquisition-wanted-mode"
          class="select select-xs w-auto"
        >
          {Phoenix.HTML.Form.options_for_select(
            [
              {"Only what you choose", "none"},
              {"Every missing album", "all"},
              {"New releases from now on", "future"},
              {"The latest album", "latest"}
            ],
            @acquisition.setting.wanted_mode
          )}
        </select>
      </label>
      <label
        :for={
          {field, label, profiles} <- [
            {:quality_profile_id, "Quality", @acquisition.quality},
            {:release_profile_id, "Release", @acquisition.release},
            {:metadata_profile_id, "Kinds", @acquisition.metadata}
          ]
        }
        class="flex items-center gap-2"
      >
        {label}
        <select
          name={"acquisition[#{field}]"}
          id={"acquisition-#{field}"}
          class="select select-xs w-auto"
        >
          {Phoenix.HTML.Form.options_for_select(
            [{"The library's", ""} | Enum.map(profiles, &{&1.name, &1.id})],
            Map.get(@acquisition.setting, field) || ""
          )}
        </select>
      </label>
      <label :for={kind <- ~w(lossless lossy)} class="flex items-center gap-2">
        {String.capitalize(kind)} into
        <select
          name={"acquisition[#{kind}_root_id]"}
          id={"acquisition-#{kind}-root"}
          class="select select-xs w-auto"
        >
          {Phoenix.HTML.Form.options_for_select(
            [
              {"The library's", ""}
              | for(
                  root <- @acquisition.roots,
                  Cantella.Acquisition.Import.holds?(root, kind),
                  do: {root.name, root.id}
                )
            ],
            Map.get(@acquisition.setting, :"#{kind}_root_id") || ""
          )}
        </select>
      </label>
      <span :if={@acquisition.setting.wanted_mode != "none"} class="text-xs text-muted">
        {mode_note(@acquisition.setting)}
      </span>
    </.form>
    """
  end

  defp wanted_summary(%ArtistSetting{wanted_mode: "all"}), do: "every missing album"
  defp wanted_summary(%ArtistSetting{wanted_mode: "future"}), do: "new releases"
  defp wanted_summary(%ArtistSetting{wanted_mode: "latest"}), do: "the latest album"
  defp wanted_summary(_none), do: "only what you choose"

  defp mode_note(%ArtistSetting{wanted_mode: "all"}),
    do: "Missing albums of the kinds counted are Wanted, now and as they're listed."

  defp mode_note(%ArtistSetting{wanted_mode: "future"}),
    do: "Albums listed from now on are Wanted."

  defp mode_note(%ArtistSetting{wanted_mode: "latest"}),
    do: "The latest album is Wanted while it's missing."

  attr :profile, :any, default: nil
  attr :can_edit, :boolean, default: false
  attr :artist, :any, required: true
  attr :scope, :any, required: true

  # What outside sources say of the artist, with the photo's credit.
  defp about(assigns) do
    assigns = assign(assigns, :facts, facts_line(assigns.profile))

    ~H"""
    <section
      :if={
        @can_edit or
          (@profile && (@profile.summary || @facts != [] || @profile.photo_source))
      }
      id="artist-about"
      class="mt-6 space-y-3 rounded-2xl border border-base-300 bg-base-200/40 p-5 text-sm"
    >
      <div class="flex items-center justify-between gap-3">
        <h2 class="text-sm font-semibold uppercase tracking-wider text-muted">About</h2>
        <button
          :if={@can_edit}
          id="refresh-profile"
          type="button"
          phx-click="refresh-profile"
          class="btn btn-ghost btn-xs"
        >
          <.icon name="hero-arrow-path" class="size-3.5" />
          {if @profile, do: "Look up again", else: "Look up a photo and summary"}
        </button>
      </div>
      <p :if={@facts != []} id="artist-facts" class="text-subtle">{Enum.join(@facts, " · ")}</p>
      <p :if={@profile && @profile.summary} id="artist-summary" class="max-w-3xl leading-relaxed">
        {@profile.summary}
        <a
          :if={@profile.summary_url}
          href={@profile.summary_url}
          target="_blank"
          rel="noopener noreferrer"
          class="link text-muted"
        >
          Wikipedia
        </a>
      </p>
      <p :if={@profile && @profile.photo_source} id="artist-photo-credit" class="text-xs text-muted">
        Photo: {@profile.photo_credit || @profile.photo_source}
        <span :if={@profile.photo_license}>({@profile.photo_license})</span>
        <a
          :if={@profile.photo_page_url}
          href={@profile.photo_page_url}
          target="_blank"
          rel="noopener noreferrer"
          class="link"
        >
          via {@profile.photo_source}
        </a>
        <span :if={!@profile.photo_page_url}>via {@profile.photo_source}</span>
      </p>
      <.live_component
        :if={@can_edit}
        module={CantellaWeb.Catalogue.ArtistPhotoComponent}
        id="artist-photo"
        artist_id={@artist.id}
        scope={@scope}
        profile={@profile}
      />
    </section>
    """
  end

  defp facts_line(nil), do: []

  defp facts_line(%{facts: facts}) do
    began = facts["begin"]
    ended = facts["end"]

    span =
      cond do
        began && ended -> "#{began} to #{ended}"
        began && facts["ended"] -> "from #{began}"
        began -> "since #{began}"
        true -> nil
      end

    [facts["type"], facts["country"], span, facts["note"], genres(facts["genres"])]
    |> Enum.reject(&is_nil/1)
  end

  defp genres([_ | _] = genres), do: Enum.join(genres, ", ")
  defp genres(_), do: nil

  attr :merge, :map, required: true
  attr :error, :string, default: nil
  attr :artist, :any, required: true

  defp merge_panel(assigns) do
    ~H"""
    <section id="merge-panel" class="panel space-y-3">
      <p class="font-medium">Merge another artist into {@artist.name}</p>
      <p class="text-sm text-muted">
        Type the name of the other artist. Their albums and tracks become {@artist.name}'s and
        the other artist goes. Your files and tags are not touched.
      </p>
      <form id="merge-form" phx-submit="find-merge" class="flex flex-wrap items-center gap-2">
        <input
          type="text"
          name="name"
          value={@merge.name}
          placeholder="The other artist's name"
          autocomplete="off"
          class="input input-sm w-72"
        />
        <button class="btn btn-sm">Find them</button>
        <button type="button" id="cancel-merge" phx-click="cancel-merge" class="btn btn-sm btn-ghost">
          Cancel
        </button>
      </form>
      <p :if={@error} id="merge-error" class="text-sm text-error">{@error}</p>
      <div :if={@merge[:other]} id="merge-confirm" class="flex flex-wrap items-center gap-2">
        <span class="text-sm">
          Merge “{@merge.other.name}” ({ngettext("1 album", "%{count} albums", @merge.moves.releases)}, {ngettext(
            "1 track",
            "%{count} tracks",
            @merge.moves.tracks
          )}) into {@artist.name}?
        </span>
        <button id="do-merge" phx-click="do-merge" class="btn btn-sm btn-primary">
          Yes, merge them
        </button>
      </div>
    </section>
    """
  end

  attr :hero, :any, required: true
  attr :photo, :any, default: nil
  attr :title, :string, required: true
  attr :aliases, :list, default: []
  attr :artist, :any, required: true
  attr :score, :any, required: true
  attr :releases, :any, required: true
  attr :appears_on, :any, required: true
  attr :years, :any, required: true
  attr :checklist, :any, required: true
  attr :discogs_link, :any, required: true
  attr :musicbrainz_link, :any, required: true
  attr :can_edit, :any, required: true
  attr :split, :any, required: true
  attr :state, :map, default: nil

  defp artist_header(assigns) do
    ~H"""
    <section
      id="artist-hero"
      class="animate-rise relative isolate z-10 -mx-1 rounded-3xl border border-base-300 bg-base-200/60 p-6 sm:p-8"
    >
      <%!-- Only the backdrop is cropped to the corners, so menus can spill out. --%>
      <div class="absolute inset-0 -z-10 overflow-hidden rounded-3xl" aria-hidden="true">
        <img
          :if={@hero}
          src={~p"/artwork/#{@hero}"}
          alt=""
          class="size-full scale-125 object-cover opacity-25 blur-3xl saturate-150"
        />
        <div class="absolute inset-0 bg-linear-to-t from-base-100/90 via-base-100/40 to-transparent" />
      </div>

      <div class="flex flex-col items-center gap-6 text-center sm:flex-row sm:items-end sm:text-left">
        <.artist_portrait
          name={@artist.name}
          hash={@photo || @hero}
          score={@score}
          class="size-36 sm:size-44"
          text="text-5xl"
        />
        <div class="min-w-0 flex-1 space-y-2">
          <p class="text-xs font-semibold uppercase tracking-wider text-muted">Artist</p>
          <h1 class="text-3xl font-semibold leading-tight tracking-tight sm:text-5xl">
            {@title}
          </h1>
          <p :if={@aliases != []} id="artist-aliases" class="text-sm text-subtle">
            <span class="text-muted">Also known as</span>
            {Enum.join(@aliases, ", ")}
          </p>
          <p class="text-sm text-subtle">
            {ngettext("1 album", "%{count} albums", length(@releases))}
            <span :if={@appears_on != []}>
              · on {ngettext("1 other", "%{count} others", length(@appears_on))}
            </span>
            <span :if={@years}>· {@years}</span>
          </p>
          <div class="flex flex-wrap items-center justify-center gap-2 pt-1 sm:justify-start">
            <span
              :if={@score}
              id="artist-completeness"
              class="badge gap-1.5 border-primary/40 bg-primary/10 text-primary"
            >
              <.icon name="hero-chart-pie-mini" class="size-3.5" />
              {@score.owned} of {@score.total} studio albums
            </span>
            <.completionist_pill
              :if={@checklist}
              level="artist"
              subject={@artist.id}
              value={@checklist.completionist}
              effective={@checklist.completionist_default}
            />
            <a
              :if={@discogs_link}
              href={"https://www.discogs.com/artist/#{@discogs_link.external_id}"}
              target="_blank"
              rel="noopener"
              class="badge badge-ghost gap-1 hover:border-base-content/40"
            >
              Discogs <.icon name="hero-arrow-up-right-mini" class="size-3.5" />
            </a>
            <a
              :if={@musicbrainz_link}
              href={"https://musicbrainz.org/artist/#{@musicbrainz_link.external_id}"}
              target="_blank"
              rel="noopener"
              class="badge badge-ghost gap-1 hover:border-base-content/40"
            >
              MusicBrainz <.icon name="hero-arrow-up-right-mini" class="size-3.5" />
            </a>
          </div>
        </div>

        <div :if={@can_edit} class="flex items-center gap-2">
          <.link navigate={~p"/artists/#{@artist.id}/edit"} id="rename-artist" class="btn btn-sm">
            <.icon name="hero-pencil-square" class="size-4" /> Rename…
          </.link>
          <div class="dropdown dropdown-end">
            <div tabindex="0" role="button" class="btn btn-sm btn-ghost btn-square" title="More">
              <.icon name="hero-ellipsis-horizontal" class="size-5" />
            </div>
            <ul
              tabindex="0"
              class="dropdown-content menu z-30 mt-2 w-52 rounded-box border border-base-300 bg-base-200 p-2 shadow-lg"
            >
              <li>
                <button id="open-merge" phx-click="open-merge">
                  <.icon name="hero-arrows-pointing-in" class="size-4" /> Merge another artist in…
                </button>
              </li>
              <li :if={!split?(@split)}>
                <.link navigate={~p"/artists/#{@artist.id}/split"} id="split-artist">
                  <.icon name="hero-scissors" class="size-4" /> Split artist…
                </.link>
              </li>
              <li>
                <.link navigate={~p"/artists/#{@artist.id}/revert"} id="revert-artist">
                  <.icon name="hero-arrow-uturn-left" class="size-4" /> Revert tags…
                </.link>
              </li>
              <li :if={@releases != []}>
                <.link
                  navigate={~p"/releases/convert?#{[ids: Enum.map_join(@releases, ",", & &1.id)]}"}
                  id="convert-artist"
                >
                  <.icon name="hero-arrow-path-rounded-square" class="size-4" /> Convert…
                </.link>
              </li>
              <li :if={@artist.added_at && @releases == []}>
                <button
                  id="remove-artist"
                  phx-click="remove-artist"
                  data-confirm={"Remove #{@artist.name}? Nothing of theirs is in the library; what's Wanted of theirs goes too."}
                  class="text-error"
                >
                  <.icon name="hero-trash" class="size-4" /> Remove artist
                </button>
              </li>
            </ul>
          </div>
        </div>
      </div>
    </section>
    """
  end

  attr :split, :any, required: true
  attr :can_edit, :any, required: true
  attr :artist, :any, required: true

  defp split_notice(assigns) do
    ~H"""
    <div
      :if={split?(@split)}
      id="artist-split"
      class="panel flex flex-wrap items-center gap-x-4 gap-y-3 bg-base-200/60"
    >
      <.icon name="hero-users" class="size-5 text-primary" />
      <p class="text-sm">
        A credit for {length(@split.split_members)} artists, listed under each of them
        <span class="text-muted">· {split_source(@split.source)}</span>
      </p>
      <div class="flex flex-wrap gap-3">
        <.link
          :for={%{member: member} <- @split.split_members}
          id={"split-member-#{member.id}"}
          navigate={~p"/artists/#{member.id}"}
          class="flex items-center gap-2 rounded-full border border-base-300 bg-base-100/60 py-1 pr-3 pl-1 text-sm hover:border-primary"
        >
          <.artist_portrait name={member.name} class="size-7" text="text-[10px]" />
          {member.name}
        </.link>
      </div>
      <div :if={@can_edit} class="ml-auto flex gap-1">
        <.link navigate={~p"/artists/#{@artist.id}/split"} class="btn btn-ghost btn-xs">
          Change…
        </.link>
        <button id="unsplit-artist" phx-click="unsplit" class="btn btn-ghost btn-xs">
          One artist
        </button>
      </div>
    </div>
    """
  end

  attr :tab, :any, required: true
  attr :box_suggestions, :any, required: true
  attr :can_edit, :any, required: true
  attr :releases, :any, required: true
  attr :credits, :map, default: %{}
  attr :appears_on, :any, required: true
  attr :boxes, :any, required: true
  attr :checklist, :any, required: true
  attr :artist, :any, required: true
  attr :states, :map, default: %{}

  defp albums_tab(assigns) do
    {others, own} = Enum.split_with(assigns.releases, &Map.has_key?(assigns.credits, &1.id))

    assigns =
      assign(assigns,
        own_releases: own,
        other_names:
          others
          |> Enum.group_by(&assigns.credits[&1.id])
          |> Enum.sort_by(fn {name, _} -> String.downcase(name) end)
      )

    ~H"""
    <%!-- Every tab is rendered, the others hidden, so switching is instant. --%>
    <div id="artist-albums" class={["space-y-8", @tab != :albums && "hidden"]}>
      <.box_suggestions suggestions={@box_suggestions} can_edit={@can_edit} />
      <.empty :if={@releases == [] and @appears_on == [] and @boxes == []} id="artist-albums-empty">
        Nothing of theirs is in the library yet.
        <.link :if={@checklist} patch={~p"/artists/#{@artist.id}?tab=discography"} class="link">
          See their Discography
        </.link>
      </.empty>
      <section :if={@own_releases != [] or @other_names != []} class="space-y-3">
        <h2 :if={@other_names != []} id="credited-as-own" class="font-semibold">
          As {@artist.name}
        </h2>
        <.cover_grid :if={@own_releases != []} id="artist-releases">
          <.release_group_card
            :for={entry <- Catalogue.by_release_group(@own_releases)}
            entry={entry}
            states={@states}
            show_artist={false}
          />
        </.cover_grid>
      </section>

      <section
        :for={{name, releases} <- @other_names}
        id={"credited-as-#{Cantella.Catalogue.key(name) |> String.replace(~r/[^a-z0-9]+/, "-")}"}
        class="space-y-3"
      >
        <h2 class="font-semibold">As {name}</h2>
        <.cover_grid id={"artist-releases-as-#{Cantella.Catalogue.key(name) |> String.replace(~r/[^a-z0-9]+/, "-")}"}>
          <.release_group_card
            :for={entry <- Catalogue.by_release_group(releases)}
            entry={entry}
            states={@states}
            show_artist={false}
          />
        </.cover_grid>
      </section>

      <section :if={@boxes != []} id="artist-box-sets" class="space-y-2">
        <h2 class="font-semibold">Box sets</h2>
        <.box_set :for={box <- @boxes} box={box} />
      </section>

      <section :if={@appears_on != []} class="space-y-3">
        <h2 class="font-semibold">Appears on</h2>
        <div id="appears-on" class="space-y-2">
          <.appearance_card
            :for={release <- @appears_on}
            release={release}
            artist_id={@artist.id}
          />
        </div>
      </section>
    </div>
    """
  end

  attr :tab, :any, required: true
  attr :current_scope, :any, required: true
  attr :artist, :any, required: true
  attr :issues, :any, required: true

  defp issues_tab(assigns) do
    ~H"""
    <div id="artist-issues" class={["space-y-8", @tab != :issues && "hidden"]}>
      <.live_component
        :if={@tab == :issues}
        module={CantellaWeb.Catalogue.BulkFieldsComponent}
        id="artist-fields"
        title="Across all their Releases"
        scope={@current_scope}
        subject={{:artist, @artist.id}}
        show_ok={false}
      />
      <section class="space-y-3">
        <h2 :if={is_list(@issues) and @issues != []} class="font-semibold">
          {ngettext("1 Release needs fixing", "%{count} Releases need fixing", length(@issues))}
        </h2>
        <.release_issues
          id="artist-issues-list"
          scope={@current_scope}
          entries={@issues}
          none="Nothing to fix on their Releases."
        />
      </section>
    </div>
    """
  end

  attr :tab, :any, required: true
  attr :acquisition, :any, required: true
  attr :checklist, :any, required: true
  attr :artist, :any, required: true
  attr :can_edit, :any, required: true
  attr :can_search, :any, required: true
  attr :wanted, :any, required: true
  attr :selecting, :any, required: true
  attr :selected, :any, required: true

  defp discography_tab(assigns) do
    ~H"""
    <div id="artist-discography" class={["space-y-4", @tab != :discography && "hidden"]}>
      <details
        :if={@acquisition}
        id="artist-wanting"
        class="group panel"
        open={@acquisition.setting.wanted_mode != "none"}
      >
        <summary class="flex cursor-pointer list-none items-center gap-2 text-sm font-semibold [&::-webkit-details-marker]:hidden">
          <.icon name="hero-arrow-down-tray" class="size-4 text-primary" /> Wanting &amp; downloads
          <span class="font-normal text-muted">· {wanted_summary(@acquisition.setting)}</span>
          <.icon
            name="hero-chevron-down-mini"
            class="ml-auto size-4 transition-transform group-[:not([open])]:-rotate-90"
          />
        </summary>
        <div class="pt-3"><.artist_acquisition acquisition={@acquisition} /></div>
      </details>
      <.empty :if={!@checklist} id="artist-discography-empty">
        No Discography yet: it comes from Discogs or MusicBrainz once {@artist.name} is linked.
      </.empty>
      <.discography
        :if={@checklist}
        checklist={@checklist}
        artist={@artist}
        can_edit={@can_edit}
        can_search={@can_search}
        wanted={@wanted}
        selecting={@selecting}
        selected={@selected}
      />
      <.selection_bar :if={@checklist} count={MapSet.size(@selected)} can_search={@can_search} />
    </div>
    """
  end

  attr :tab, :any, required: true
  attr :related, :any, required: true

  defp related_tab(assigns) do
    ~H"""
    <div id="artist-related" class={[@tab != :related && "hidden"]}>
      <div class="grid grid-cols-2 gap-x-4 gap-y-6 sm:grid-cols-4 lg:grid-cols-6">
        <.link
          :for={related <- @related}
          id={"artist-related-#{Base.url_encode64(related.key, padding: false)}"}
          navigate={~p"/artists/add?#{[name: related.name]}"}
          class="group flex flex-col items-center text-center"
          title={"Add #{related.name}"}
        >
          <.artist_portrait name={related.name} class="size-24" text="text-3xl" />
          <p class="mt-3 line-clamp-2 text-sm font-medium group-hover:underline">
            {related.name}
          </p>
          <p class="text-xs text-muted">{related_reason(hd(related.reasons))}</p>
        </.link>
      </div>
    </div>
    """
  end

  attr :tab, :any, required: true
  attr :discogs_link, :any, required: true
  attr :can_edit, :any, required: true
  attr :musicbrainz_link, :any, required: true

  defp sources_tab(assigns) do
    ~H"""
    <div id="artist-sources" class={["space-y-4", @tab != :sources && "hidden"]}>
      <.discogs_link :if={@discogs_link} link={@discogs_link} can_edit={@can_edit} />
      <.empty :if={!@discogs_link and !@musicbrainz_link} id="artist-sources-empty">
        Not linked to Discogs or MusicBrainz yet.
      </.empty>
      <p :if={@musicbrainz_link} class="panel text-sm">
        MusicBrainz:
        <a
          href={"https://musicbrainz.org/artist/#{@musicbrainz_link.external_id}"}
          target="_blank"
          rel="noopener"
          class="link"
        >
          {@musicbrainz_link.name || @musicbrainz_link.external_id}
        </a>
      </p>
    </div>
    """
  end
end
