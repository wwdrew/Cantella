defmodule CantellaWeb.ReleaseComponents do
  @moduledoc """
  The Release page's own sections: its header, its tracks by disc, its
  values, its other editions, and how its latest Tag Change and Rename went.
  """
  use CantellaWeb, :html

  import CantellaWeb.CatalogueComponents
  import CantellaWeb.ProvenanceComponents
  import CantellaWeb.AudioFileComponents

  alias Cantella.Catalogue
  alias Cantella.Library.FileType
  alias CantellaWeb.Format

  attr :release, :map, required: true
  attr :discs, :list, required: true
  attr :upgrade, :map, default: nil
  attr :collection_media, :list, default: [], doc: "this edition's Discogs media, on the cover"
  attr :collection_others, :list, default: []
  attr :can_edit, :boolean, required: true
  attr :edition_count, :integer, default: 1, doc: "held editions in this Release Group"
  attr :group_path, :string, default: nil, doc: "overview path when edition_count > 1"
  attr :title_path, :string, default: nil, doc: "where the title leads: the album's editions"
  attr :state, :map, default: nil, doc: "`Severity.Releases` state, as a border on the cover"
  slot :badges, doc: "more badges beside the editions count"

  @doc "Calm hero: cover, title, Edit tags."
  def release_header(assigns) do
    ~H"""
    <section
      id="release-hero"
      class="animate-rise relative isolate z-10 -mx-1 rounded-3xl border border-base-300 bg-base-200/60 p-4 sm:p-6"
    >
      <div class="absolute inset-0 -z-10 overflow-hidden rounded-3xl" aria-hidden="true">
        <img
          :if={@release.artwork_hash}
          src={~p"/artwork/#{@release.artwork_hash}"}
          alt=""
          class="size-full scale-125 object-cover opacity-25 blur-3xl saturate-150"
        />
        <div class="absolute inset-0 bg-linear-to-t from-base-100/90 via-base-100/40 to-transparent" />
      </div>

      <div class="flex flex-col gap-4 sm:flex-row sm:items-center">
        <.cover
          hash={@release.artwork_hash}
          alt={@release.title}
          file_types={@release.file_types}
          media={@collection_media}
          state={@state}
          class="size-32 shrink-0 shadow-md sm:size-40"
        />
        <div class="min-w-0 flex-1 space-y-1.5">
          <p class="text-xs font-semibold uppercase tracking-wider text-muted">
            {if @release.compilation, do: "Compilation", else: "Release"}
          </p>
          <h1 class="text-2xl font-semibold leading-tight tracking-tight sm:text-3xl">
            <.link
              :if={@title_path}
              id="release-title"
              navigate={@title_path}
              title="See every edition of this album"
              class="hover:underline"
            >
              {@release.title}
            </.link>
            <span :if={!@title_path}>{@release.title}</span>
          </h1>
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
            <span :if={@release.date} class="text-muted">· {@release.date}</span>
          </p>
          <p class="text-sm text-muted">
            {ngettext("1 track", "%{count} tracks", length(@release.tracks))}
            <span :if={length(@discs) > 1}>· {length(@discs)} discs</span>
            · {Format.duration(total_length(@release.tracks))}
            <span :if={summary = edition_summary(@release)} class="text-faint">
              · {summary}
            </span>
          </p>
          <div
            :if={(@edition_count > 1 and !!@group_path) or @badges != []}
            class="flex flex-wrap items-center gap-1.5 pt-0.5"
          >
            <.link
              :if={@edition_count > 1 and @group_path}
              id="badge-editions"
              navigate={@group_path}
              class="badge badge-sm badge-ghost gap-1 border-base-300 hover:border-base-content/40"
            >
              {@edition_count} editions
            </.link>
            {render_slot(@badges)}
          </div>
          <p :if={@upgrade} id="release-upgrade" class="text-sm text-subtle">
            You have this as {Cantella.Acquisition.Rules.quality_name(@upgrade.held)}, and your target quality is {Cantella.Acquisition.Rules.quality_name(
              @upgrade.cutoff
            )}. <span :if={@upgrade.wanted} class="text-primary">An upgrade is Wanted.</span>
            <button
              :if={!@upgrade.wanted and @can_edit}
              id="want-upgrade"
              phx-click="want-upgrade"
              class="link"
            >
              Want an upgrade
            </button>
          </p>
          <p
            :if={@collection_others != []}
            id="your-discogs-note"
            class="text-sm text-subtle"
          >
            <.icon name="hero-circle-stack" class="size-4 align-text-bottom" />
            <.link navigate={~p"/your-discogs"} class="hover:underline">
              <span id="your-discogs-other-editions">
                You also own this on {Enum.join(@collection_others, ", ")}.
              </span>
            </.link>
          </p>
        </div>

        <div :if={@can_edit} class="flex items-center gap-2">
          <.link
            patch={~p"/releases/#{@release.id}?panel=edit"}
            id="edit-tags"
            class="btn btn-sm"
          >
            <.icon name="hero-pencil-square" class="size-4" /> Edit tags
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
                <.link patch={~p"/releases/#{@release.id}?panel=revert"} id="revert-tags">
                  <.icon name="hero-arrow-uturn-left" class="size-4" /> Revert tags…
                </.link>
              </li>
              <li>
                <.link patch={~p"/releases/#{@release.id}?panel=move"} id="move-tracks">
                  <.icon name="hero-arrows-right-left" class="size-4" /> Move tracks…
                </.link>
              </li>
              <li>
                <.link patch={~p"/releases/#{@release.id}?panel=add"} id="add-files">
                  <.icon name="hero-plus" class="size-4" /> Add files…
                </.link>
              </li>
              <li>
                <.link patch={~p"/releases/#{@release.id}?panel=discs"} id="renumber-discs">
                  <.icon name="hero-list-bullet" class="size-4" /> Renumber discs…
                </.link>
              </li>
              <li>
                <.link patch={~p"/releases/#{@release.id}?panel=rename"} id="rename-release">
                  <.icon name="hero-folder-arrow-down" class="size-4" /> Rename files…
                </.link>
              </li>
              <li>
                <.link patch={~p"/releases/#{@release.id}?panel=convert"} id="convert-release">
                  <.icon name="hero-arrow-path-rounded-square" class="size-4" /> Convert…
                </.link>
              </li>
              <li :if={!@release.uncatalogued_kind}>
                <button id="uncatalogued-mark" type="button" phx-click="uncatalogued-edit">
                  <.icon name="hero-archive-box" class="size-4" /> Mark as uncatalogued…
                </button>
              </li>
            </ul>
          </div>
        </div>
      </div>
    </section>
    """
  end

  attr :chips, :list, required: true

  @doc "Needs-attention chips that patch to the right tab (and section)."
  def problem_chips(assigns) do
    ~H"""
    <div
      :if={@chips != []}
      id="release-problems"
      class="flex flex-wrap gap-2"
    >
      <.link
        :for={chip <- @chips}
        id={chip.id}
        patch={chip.patch}
        class={[
          "badge gap-1.5 border transition-colors",
          chip[:tone] == :warning && "badge-warning badge-soft",
          chip[:tone] == :error && "badge-error badge-soft",
          chip[:tone] not in [:warning, :error] &&
            "badge-ghost border-base-300 hover:border-base-content/40"
        ]}
      >
        <.icon :if={chip[:icon]} name={chip.icon} class="size-3.5" />
        {chip.label}
      </.link>
    </div>
    """
  end

  attr :discs, :list, required: true
  attr :release, :map, required: true
  attr :can_edit, :boolean, required: true
  attr :accuracy_by_file, :map, default: %{}, doc: "AccurateRip/CTDB by Audio File ID"
  attr :replaygain_by_file, :map, default: %{}, doc: "`%{tone, title}` by Audio File ID"
  attr :expanded_track_id, :string, default: nil
  attr :expanded_detail, :map, default: nil

  @doc "Tracks tab: the tracklist takes the width (cover stays in the hero)."
  def tracks_layout(assigns) do
    ~H"""
    <div id="release-tracks" class="min-w-0">
      <.discs
        discs={@discs}
        release={@release}
        can_edit={@can_edit}
        accuracy_by_file={@accuracy_by_file}
        replaygain_by_file={@replaygain_by_file}
        expanded_track_id={@expanded_track_id}
        expanded_detail={@expanded_detail}
      />
    </div>
    """
  end

  attr :discs, :list, required: true
  attr :release, :map, required: true
  attr :can_edit, :boolean, default: false
  attr :accuracy_by_file, :map, default: %{}
  attr :replaygain_by_file, :map, default: %{}
  attr :expanded_track_id, :string, default: nil
  attr :expanded_detail, :map, default: nil

  @doc "Each disc's tracks, with the files that hold them."
  def discs(assigns) do
    ~H"""
    <section :for={{disc, tracks} <- @discs} id={"disc-#{disc}"} class="space-y-1">
      <h2 :if={length(@discs) > 1} class="pt-2 text-sm font-semibold text-subtle">
        Disc {disc}
        <span
          :if={name = Cantella.Catalogue.DiscNames.of(@release.title, tracks)}
          id={"disc-#{disc}-name"}
          class="font-normal"
        >
          · {name}
        </span>
      </h2>
      <ol class="row-list">
        <li
          :for={track <- tracks}
          id={"track-#{track.id}"}
          class={[
            "group text-sm transition-colors",
            @expanded_track_id == track.id && "bg-base-200/35"
          ]}
        >
          <div class="relative flex items-center gap-2 px-2 py-2 hover:bg-base-200/50 sm:gap-3 sm:px-3">
            <button
              :if={track.audio_files != []}
              id={"toggle-track-#{track.id}"}
              type="button"
              phx-click="toggle-track"
              phx-value-id={track.id}
              aria-expanded={to_string(@expanded_track_id == track.id)}
              aria-controls={"track-detail-#{track.id}"}
              class="btn btn-ghost btn-xs btn-square shrink-0 text-faint hover:bg-transparent hover:text-base-content"
              title={if @expanded_track_id == track.id, do: "Collapse", else: "Expand"}
            >
              <.icon
                name="hero-chevron-right-mini"
                class={[
                  "size-4 transition-transform duration-150",
                  @expanded_track_id == track.id && "rotate-90"
                ]}
              />
            </button>
            <span
              :if={track.audio_files == []}
              class="grid size-6 shrink-0 place-items-center text-faint"
            >
              ·
            </span>
            <span class="w-6 shrink-0 text-right tabular-nums text-faint">
              {track.track_number}
            </span>
            <div class="min-w-0 flex-1">
              <p class="truncate">{track.title}</p>
              <p
                :if={track.artist && track.artist_id != @release.artist_id}
                class="truncate text-xs text-muted"
              >
                <.link navigate={~p"/artists/#{track.artist.id}"} class="hover:underline">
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
            <span class="flex shrink-0 items-center gap-1">
              <.track_glance
                :if={best = List.first(best_first(track.audio_files))}
                track_id={track.id}
                accuracy={@accuracy_by_file[best.id]}
                replaygain={@replaygain_by_file[best.id]}
              />
            </span>
            <span class="flex shrink-0 gap-1">
              <.link
                :for={file <- best_first(track.audio_files)}
                navigate={~p"/library/files/#{file.id}"}
                class={[
                  "badge badge-sm badge-ghost",
                  file.missing_since && "line-through opacity-60"
                ]}
                title={file.relative_path}
              >
                {Format.file_type(FileType.of(file))}
              </.link>
            </span>
            <span class="w-12 shrink-0 text-right tabular-nums text-muted">
              {Format.duration(track.recording.length_ms)}
            </span>
            <.link
              :if={@can_edit}
              id={"edit-track-tags-#{track.id}"}
              patch={~p"/releases/#{@release.id}?#{[panel: "edit", track: track.id]}"}
              class="btn btn-ghost btn-xs btn-square opacity-0 group-hover:opacity-100 focus-visible:opacity-100"
              title="Edit track tags"
            >
              <.icon name="hero-pencil-square-mini" class="size-4" />
            </.link>
          </div>
          <div
            :if={@expanded_track_id == track.id and @expanded_detail}
            id={"track-detail-#{track.id}"}
            class="animate-rise pb-3 pl-8 pr-2 sm:pl-10 sm:pr-3"
          >
            <.file_detail
              id_prefix={"track-#{track.id}-"}
              file={@expanded_detail.file}
              facts={@expanded_detail.facts}
              baseline={@expanded_detail.baseline}
              versions={@expanded_detail.versions}
              value_rows={@expanded_detail.value_rows}
              can_edit={false}
              embedded?={true}
            />
          </div>
        </li>
      </ol>
    </section>
    """
  end

  attr :track_id, :string, required: true
  attr :accuracy, :any, default: nil
  attr :replaygain, :map, default: nil

  defp track_glance(assigns) do
    assigns =
      assign(assigns,
        ar: accuraterip_icon(assigns.accuracy),
        rg: replaygain_icon(assigns.replaygain)
      )

    ~H"""
    <.track_status_icon
      :if={@ar}
      id={"track-ar-#{@track_id}"}
      icon={@ar}
      title={CantellaWeb.RipComponents.accuracy_label(@accuracy)}
    />
    <.track_status_icon :if={@rg} id={"track-rg-#{@track_id}"} icon={@rg} title={@rg.title} />
    """
  end

  attr :id, :string, required: true
  attr :icon, :map, required: true
  attr :title, :string, required: true

  defp track_status_icon(assigns) do
    ~H"""
    <span
      id={@id}
      title={@title}
      class={[
        "inline-flex",
        @icon.tone == :ok && "text-success",
        @icon.tone == :warning && "text-warning",
        @icon.tone == :error && "text-error",
        @icon.tone == :muted && "text-faint"
      ]}
    >
      <.icon name={@icon.name} class="size-4" />
      <span class="sr-only">{@title}</span>
    </span>
    """
  end

  defp accuraterip_icon(%{verdict: :accurate}),
    do: %{name: "hero-check-badge-mini", tone: :ok}

  defp accuraterip_icon(%{verdict: :disagrees}),
    do: %{name: "hero-x-circle-mini", tone: :error}

  defp accuraterip_icon(%{verdict: :not_found}),
    do: %{name: "hero-question-mark-circle-mini", tone: :muted}

  defp accuraterip_icon(_), do: nil

  defp replaygain_icon(%{tone: tone, title: title})
       when tone in [:ok, :warning, :error, :muted] do
    name =
      case tone do
        :ok -> "hero-speaker-wave-mini"
        :warning -> "hero-speaker-x-mark-mini"
        :error -> "hero-speaker-x-mark-mini"
        :muted -> "hero-speaker-wave-mini"
      end

    %{name: name, tone: tone, title: title}
  end

  defp replaygain_icon(_), do: nil

  attr :rows, :list, required: true
  attr :release, :map, required: true
  attr :can_edit, :boolean, required: true

  @doc "The Release's values, where each came from, and their locks."
  def release_values(assigns) do
    ~H"""
    <section :if={@release.tracks != []} id="release-values" class="space-y-1">
      <div class="flex flex-wrap items-center gap-2 pt-2">
        <h2 class="text-sm font-semibold text-subtle">Values</h2>
        <span :if={Enum.all?(@rows, & &1.lock)} id="release-locked" class="badge badge-sm">
          <.icon name="hero-lock-closed" class="size-3" /> Locked
        </span>
        <.link
          :if={@can_edit}
          patch={~p"/releases/#{@release.id}?panel=edit"}
          id="edit-tags-metadata"
          class="btn btn-ghost btn-xs"
        >
          <.icon name="hero-pencil-square" class="size-3.5" /> Edit tags
        </.link>
        <button
          :if={@can_edit}
          id={if Enum.all?(@rows, & &1.lock), do: "unlock-all", else: "lock-all"}
          type="button"
          phx-click={if Enum.all?(@rows, & &1.lock), do: "unlock-all", else: "lock-all"}
          class="btn btn-ghost btn-xs ml-auto"
        >
          {if Enum.all?(@rows, & &1.lock), do: "Unlock all", else: "Lock all"}
        </button>
      </div>
      <div class="rounded-box border border-base-300 px-4 py-1">
        <.values_table
          id="release-value"
          rows={@rows}
          release_id={@release.id}
          can_edit={@can_edit}
        />
      </div>
    </section>
    """
  end

  attr :release, :map, required: true

  def edition_details(assigns) do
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
    <dl :if={@details != []} id="edition-details" class="flex flex-col gap-1 text-sm">
      <div :for={{field, label, value} <- @details} id={"edition-#{field}"} class="flex gap-2">
        <dt class="shrink-0 text-muted">{label}</dt>
        <dd class="min-w-0 font-medium">{value}</dd>
      </div>
    </dl>
    """
  end

  # Label / media / country for the hero line — not the title or year.
  defp edition_summary(release) do
    label = [release.label, release.catalog_number] |> Enum.reject(&is_nil/1) |> Enum.join(" ")

    [release.media, label, release.country]
    |> Enum.reject(&(&1 in [nil, ""]))
    |> case do
      [] -> nil
      parts -> Enum.join(parts, " · ")
    end
  end

  defp best_first(files), do: FileType.best_first(files)

  defp total_length(tracks) do
    tracks |> Enum.map(&(&1.recording.length_ms || 0)) |> Enum.sum()
  end

  attr :candidates, :list, required: true
  attr :merge, :map, default: nil
  attr :can_edit, :boolean, required: true

  # Shown above the tabs: the same album catalogued as two Releases.
  def merge_candidates(assigns) do
    ~H"""
    <div :if={@can_edit and @candidates != []} id="merge-candidates" class="alert text-sm">
      <.icon name="hero-arrows-pointing-in" class="size-5" />
      <div class="space-y-2">
        <p class="font-medium">Has this album been split up?</p>
        <p :for={c <- @candidates} id={"merge-candidate-#{c.release.id}"}>
          <.link navigate={~p"/releases/#{c.release.id}"} class="link">{c.release.title}</.link>
          <span class="text-muted">· {edition_line(c.release)} · {c.tracks} tracks</span>
          <button
            type="button"
            phx-click="merge-preview"
            phx-value-other={c.release.id}
            class="btn btn-xs ml-2"
          >
            Merge them
          </button>
        </p>
        <button
          :if={length(@candidates) > 1}
          type="button"
          id="merge-all"
          phx-click="merge-preview"
          phx-value-other="all"
          class="btn btn-xs btn-primary"
        >
          Merge all into one
        </button>
        <div :if={@merge} id="merge-preview" class="space-y-2 rounded-box bg-base-200 p-3">
          <p :if={!is_map_key(@merge, :merges)}>
            {@merge.files} {if @merge.files == 1, do: "file", else: "files"} of “{@merge.drop.title}”
            will have their MusicBrainz album ID changed to the one on “{@merge.keep.title}”,
            so they join it as one release. You can undo it from the tag changes.
          </p>
          <p :if={is_map_key(@merge, :merges)}>
            {Enum.sum(Enum.map(@merge.merges, & &1.files))} files across {length(@merge.merges)} other
            parts will have their MusicBrainz album ID changed to the one on
            “{@merge.keep.title}” ({edition_line(@merge.keep)}), so they all join it as one
            release. You can undo each from the tag changes.
          </p>
          <div class="flex gap-2">
            <button
              type="button"
              id="merge-confirm"
              phx-click="merge-confirm"
              class="btn btn-sm btn-primary"
            >
              Merge and write the tags
            </button>
            <button type="button" phx-click="merge-cancel" class="btn btn-sm btn-ghost">
              Cancel
            </button>
          </div>
        </div>
      </div>
    </div>
    """
  end

  attr :release, :map, required: true
  attr :editions, :list, required: true
  attr :choices, :list, required: true
  attr :disagreements, :list, required: true
  attr :can_edit, :boolean, required: true

  # Other editions in the library, choosing what's the same album, and
  # where tags and choices disagree.
  def release_grouping(assigns) do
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
            <span class="text-muted">· {edition_line(edition)}</span>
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
        <label for="same-album-other" class="text-subtle">Same album as</label>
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

  attr :change, :map, required: true
  attr :id, :string, default: "tag-change-status"

  # The latest Tag Change: live while it's written, then its outcome.
  def change_status(assigns) do
    counts = Enum.frequencies_by(assigns.change.files, & &1.status)
    written = counts[:written] || 0

    assigns =
      assign(assigns,
        counts: counts,
        written: written,
        total: written + (counts[:pending] || 0),
        undo_id:
          if(assigns.id == "tag-change-status", do: "undo-change", else: "#{assigns.id}-undo")
      )

    ~H"""
    <div
      id={@id}
      data-status={@change.status}
      class={[
        "alert text-sm",
        @change.status == :completed && (@counts[:unwritten] || 0) > 0 && "alert-warning",
        @change.status == :completed && (@counts[:unwritten] || 0) == 0 && "alert-success"
      ]}
    >
      <%= if @change.status in [:pending, :running] do %>
        <div class="w-full space-y-1">
          <p>
            Writing tags ({@change.summary}): {@written} of {@total} files…
          </p>
          <%!-- With no files to count (folder images only), it just moves. --%>
          <progress
            class="progress progress-primary w-full"
            value={@total > 0 && @written}
            max={@total > 0 && @total}
          />
        </div>
      <% else %>
        <%= if (@counts[:written] || 0) == 0 do %>
          <.icon name="hero-pause-circle" class="size-5" />
          <span>Edit kept ({@change.summary}), but not in any file yet. See below.</span>
        <% else %>
          <.icon name="hero-check-circle" class="size-5" />
          <.link
            id={@undo_id}
            {undo_link(@change)}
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
  def rename_status(assigns) do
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
  defp undo_link(%{kind: kind} = change) when kind in [:move, :add_files],
    do: %{navigate: ~p"/tags/changes/#{change.id}?undo=1"}

  # Anything else opens Revert in place, on this page.
  defp undo_link(change),
    do: %{patch: ~p"/releases/#{change.release_id}?#{[panel: "revert", undo: change.id]}"}

  attr :discs, :map, required: true, doc: "`Cantella.Catalogue.Discs.for_release/1`"
  attr :preview, :any, default: nil, doc: "`Discs.tag_preview/2`, while one is shown"
  attr :can_edit, :boolean, default: false

  @doc """
  The discs of an album, each with its name and its own catalogue number. A
  number that is only a suggestion is flagged to check; an Editor confirms or
  corrects it, and may then write each disc's number and name to its files,
  after a look at what would change.
  """
  def disc_panel(assigns) do
    ~H"""
    <section :if={@discs.discs != []} id="discs" class="panel space-y-3">
      <h2 class="font-semibold">Discs</h2>

      <p :if={@discs.verify?} id="discs-verify" class="alert alert-warning text-sm">
        MusicBrainz lists {length(@discs.numbers)} catalogue numbers for this set but doesn't say
        which disc has which. These are Cantella's guess from their order. Check them against
        your discs.
      </p>

      <form id="disc-details-form" phx-submit="discs-confirm" class="space-y-2">
        <ul class="space-y-2">
          <li
            :for={disc <- @discs.discs}
            id={"disc-row-#{disc.number}"}
            class="grid gap-2 sm:grid-cols-[4rem_1fr_1fr_auto] sm:items-center"
          >
            <span class="font-medium">Disc {disc.number}</span>
            <%= if @can_edit do %>
              <input
                name={"discs[#{disc.number}][title]"}
                value={disc.title}
                placeholder="No name"
                aria-label={"Disc #{disc.number} name"}
                class="input input-sm"
              />
              <input
                name={"discs[#{disc.number}][catalog_number]"}
                value={disc.catalog_number}
                placeholder="No catalogue number"
                aria-label={"Disc #{disc.number} catalogue number"}
                class="input input-sm"
              />
            <% else %>
              <span>{disc.title || "No name"}</span>
              <span>{disc.catalog_number || "No catalogue number"}</span>
            <% end %>
            <span class="flex flex-wrap items-center gap-1 text-xs text-muted">
              <span class="badge badge-sm badge-ghost">
                {disc.tracks}{if disc.expected, do: " of #{disc.expected}"} {if disc.tracks == 1,
                  do: "track",
                  else: "tracks"}
              </span>
              <span
                :if={disc.catalog_source == :suggested}
                id={"disc-row-#{disc.number}-suggested"}
                class="badge badge-sm badge-warning"
              >
                To check
              </span>
              <span :if={disc.catalog_source == :confirmed} class="badge badge-sm badge-success">
                Confirmed
              </span>
              <span :if={disc.title_source == :musicbrainz} class="badge badge-sm badge-ghost">
                Name from MusicBrainz
              </span>
            </span>
          </li>
        </ul>
        <div :if={@can_edit} class="flex flex-wrap gap-2">
          <button id="discs-confirm" class="btn btn-sm btn-primary">Confirm these</button>
          <button
            :if={
              Enum.any?(
                @discs.discs,
                &(&1.catalog_source == :confirmed or &1.title_source == :confirmed)
              )
            }
            id="discs-forget"
            type="button"
            phx-click="discs-forget"
            class="btn btn-sm btn-ghost"
          >
            Undo confirming
          </button>
          <button
            :if={
              Enum.any?(
                @discs.discs,
                &(&1.catalog_source == :confirmed or &1.title_source == :confirmed)
              )
            }
            id="discs-preview"
            type="button"
            phx-click="discs-preview"
            class="btn btn-sm"
          >
            Write these to the files…
          </button>
        </div>
      </form>

      <div :if={@preview} id="discs-write-preview" class="space-y-2 text-sm">
        <p :if={@preview.groups == [] and @preview.unwritable == 0}>
          Nothing to write: the files already say this.
        </p>
        <ul :if={@preview.groups != []} class="list-disc pl-5">
          <li :for={g <- @preview.groups}>
            {g.files} {if g.files == 1, do: "file", else: "files"}: {if g.catalog_number,
              do: "catalogue number #{g.catalog_number}"}{if g.catalog_number &&
                                                               g.title,
                                                             do: ", "}{if g.title,
              do: "disc name “#{g.title}”"}
          </li>
        </ul>
        <p :if={@preview.unwritable > 0} class="text-muted">
          {@preview.unwritable} {if @preview.unwritable == 1, do: "file", else: "files"} can't be written to right now.
        </p>
        <p class="text-muted">You can undo it from the tag changes.</p>
        <div class="flex gap-2">
          <button
            :if={@preview.groups != []}
            id="discs-write"
            phx-click="discs-write"
            class="btn btn-sm btn-primary"
          >
            Write the tags
          </button>
          <button phx-click="discs-cancel" class="btn btn-sm btn-ghost">Cancel</button>
        </div>
      </div>
    </section>
    """
  end

  attr :state, :map, default: nil, doc: "`Severity.Releases` state"
  attr :acknowledged, :list, default: [], doc: "kinds an Editor has said are fine"
  attr :can_edit, :boolean, default: false

  @doc """
  What this album still needs, graded: wrong things first, then details that
  differ, then notes. A detail or note can be acknowledged ("this is fine")
  and stays quiet until you press "show again".
  """
  def release_state_panel(assigns) do
    ~H"""
    <section
      :if={@state != nil or @acknowledged != []}
      id="release-state"
      class="panel space-y-2"
    >
      <p :if={@state} class="flex flex-wrap items-center gap-2 font-medium">
        <span
          id="release-state-level"
          class={["badge badge-sm", level_badge(@state.level)]}
        >
          {Cantella.Severity.label(@state.level)}
        </span>
        <span>
          {if @state.level == :note, do: "Only notes", else: "This album needs a look"}
        </span>
      </p>

      <ul :if={@state} class="space-y-1 text-sm">
        <li
          :for={reason <- @state.reasons}
          id={"state-#{reason.kind}"}
          class="flex flex-wrap items-center gap-2"
        >
          <span class={["badge badge-xs", level_badge(reason.level)]}>
            {Cantella.Severity.label(reason.level)}
          </span>
          <span>{reason.title}</span>
          <button
            :if={@can_edit and reason.level != :wrong}
            id={"acknowledge-#{reason.kind}"}
            type="button"
            phx-click="acknowledge"
            phx-value-kind={reason.kind}
            class="btn btn-ghost btn-xs"
          >
            This is fine
          </button>
        </li>
      </ul>

      <p :if={@acknowledged != []} id="acknowledged" class="text-xs text-muted">
        Said to be fine:
        <span :for={kind <- @acknowledged} class="mr-2">
          {kind |> String.replace("_", " ") |> String.capitalize()}
          <button
            :if={@can_edit}
            id={"unacknowledge-#{kind}"}
            type="button"
            phx-click="unacknowledge"
            phx-value-kind={kind}
            class="link"
          >
            show again
          </button>
        </span>
      </p>
    </section>
    """
  end

  defp level_badge(:wrong), do: "badge-error"
  defp level_badge(:differs), do: "badge-warning"
  defp level_badge(:note), do: "badge-ghost"
end
