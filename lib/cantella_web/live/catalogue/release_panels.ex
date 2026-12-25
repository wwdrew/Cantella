defmodule CantellaWeb.Catalogue.ReleasePanels do
  @moduledoc """
  The panels of a Release's page that only show what they're given: what
  there is to fix, the files, the sources and the metadata. The page loads
  the data and handles the events; these draw it.
  """
  use CantellaWeb, :html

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

  alias Cantella.{}

  alias CantellaWeb.Catalogue.ReleaseToFix
  alias CantellaWeb.Format

  @doc "Where a tab of a Release's page is."
  def tab_path(release_id, :tracks), do: ~p"/releases/#{release_id}"
  def tab_path(release_id, tab), do: ~p"/releases/#{release_id}?tab=#{tab}"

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
  def to_fix(assigns) do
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
  def progress(%{status: status} = change, _watched) when status in [:pending, :running],
    do: change

  def progress(%{id: id} = change, id), do: change
  def progress(_change, _watched), do: nil

  def writing?(%{status: status}), do: status in [:pending, :running]
  def writing?(_), do: false

  # Things to know about that aren't on the list of fixes.
  def extra_chips(assigns) do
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
  def needs_source_link?(assigns) do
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

  def incomplete_copies?(%{copies: copies, release: release}) do
    Enum.any?(copies, &(&1.tracks < length(release.tracks)))
  end

  def replaygain_attention?(sets),
    do: Enum.any?(sets, &(&1.status in [:missing, :outdated]))

  def rip_attention?(%{rip_logs: logs, rip_verifications: verifications}) do
    # verifications is `%{audio_file_id => Verification}` (#rips).
    Enum.any?(logs, &(&1.problems not in [nil, []])) or
      Enum.any?(verifications, fn {_id, v} -> v.verdict == :mismatch end)
  end

  # AccurateRip/CTDB answers keyed by the Audio File each log track describes.
  def accuracy_by_file(logs, verifications, lookups) do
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
  def replaygain_by_file(sets) do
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

  attr :release, :any, required: true

  # Whether this copy is boxed, or the album is also held in a box.
  def box_notice(assigns) do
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
  def missing_sentence(missing) do
    {what, plural?} = Cantella.Catalogue.MissingTracks.describe(missing)

    "#{what} of this edition #{if plural?, do: "aren't", else: "isn't"} here, and you've said that's all you have."
  end

  def files_panel(assigns) do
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

  def sources_panel(assigns) do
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

  def metadata_panel(assigns) do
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
