defmodule CantellaWeb.ReleaseComponents do
  @moduledoc """
  The Release page's own sections: its header, its tracks by disc, its
  values, its other editions, and how its latest Tag Change and Rename went.
  """
  use CantellaWeb, :html

  import CantellaWeb.CatalogueComponents
  import CantellaWeb.ProvenanceComponents

  alias Cantella.Catalogue
  alias Cantella.Library.FileType
  alias CantellaWeb.Format

  attr :release, :map, required: true
  attr :discs, :list, required: true
  attr :upgrade, :map, default: nil
  attr :collection_edition, :boolean, default: false
  attr :collection_media, :list, default: []
  attr :collection_others, :list, default: []
  attr :can_edit, :boolean, required: true

  @doc "The cover, title and artist, what's held, and what can be done to it."
  def release_header(assigns) do
    ~H"""
    <div class="flex flex-col gap-6 sm:flex-row sm:items-end">
      <.cover
        hash={@release.artwork_hash}
        alt={@release.title}
        file_types={@release.file_types}
        class="w-48 shrink-0 shadow-lg sm:w-56"
      />
      <div class="min-w-0 space-y-1">
        <p class="text-xs font-medium uppercase tracking-wider text-muted">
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
          <span :if={@release.date} class="text-muted">· {@release.date}</span>
        </p>
        <p class="text-sm text-muted">
          {ngettext("1 track", "%{count} tracks", length(@release.tracks))}
          <span :if={length(@discs) > 1}>· {length(@discs)} discs</span>
          · {Format.duration(total_length(@release.tracks))}
        </p>
        <.edition_details release={@release} />
        <p :if={@upgrade} id="release-upgrade" class="text-sm text-subtle">
          Held as {Cantella.Acquisition.Rules.quality_name(@upgrade.held)}, below the cutoff ({Cantella.Acquisition.Rules.quality_name(
            @upgrade.cutoff
          )}). <span :if={@upgrade.wanted} class="text-primary">An upgrade is Wanted.</span>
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
          :if={@collection_edition or @collection_others != []}
          id="your-discogs-note"
          class="text-sm text-subtle"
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
          :if={@can_edit}
          navigate={~p"/releases/#{@release.id}/edit"}
          id="edit-tags"
          class="btn btn-sm mt-2"
        >
          <.icon name="hero-pencil-square" class="size-4" /> Edit tags
        </.link>
        <.link
          :if={@can_edit}
          navigate={~p"/releases/#{@release.id}/revert"}
          id="revert-tags"
          class="btn btn-sm btn-ghost mt-2"
        >
          <.icon name="hero-arrow-uturn-left" class="size-4" /> Revert…
        </.link>
        <.link
          :if={@can_edit}
          navigate={~p"/releases/#{@release.id}/move"}
          id="move-tracks"
          class="btn btn-sm btn-ghost mt-2"
        >
          <.icon name="hero-arrows-right-left" class="size-4" /> Move tracks…
        </.link>
        <.link
          :if={@can_edit}
          navigate={~p"/releases/#{@release.id}/rename"}
          id="rename-files"
          class="btn btn-sm btn-ghost mt-2"
        >
          <.icon name="hero-folder-arrow-down" class="size-4" /> Rename files…
        </.link>
        <.link
          :if={@can_edit}
          navigate={~p"/releases/#{@release.id}/convert"}
          id="convert-release"
          class="btn btn-sm btn-ghost mt-2"
        >
          <.icon name="hero-arrow-path-rounded-square" class="size-4" /> Convert…
        </.link>
      </div>
    </div>
    """
  end

  attr :discs, :list, required: true
  attr :release, :map, required: true

  @doc "Each disc's tracks, with the files that hold them."
  def discs(assigns) do
    ~H"""
    <section :for={{disc, tracks} <- @discs} id={"disc-#{disc}"} class="space-y-1">
      <h2 :if={length(@discs) > 1} class="pt-2 text-sm font-semibold text-subtle">
        Disc {disc}
      </h2>
      <ol class="row-list">
        <li
          :for={track <- tracks}
          id={"track-#{track.id}"}
          class="relative flex items-center gap-3 px-3 py-2 text-sm hover:bg-base-200/60 sm:px-4"
        >
          <span class="w-6 shrink-0 text-right tabular-nums text-faint">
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
              class="truncate text-xs text-muted"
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
          <span class="w-12 shrink-0 text-right tabular-nums text-muted">
            {Format.duration(track.recording.length_ms)}
          </span>
        </li>
      </ol>
    </section>
    """
  end

  attr :rows, :list, required: true
  attr :release, :map, required: true
  attr :can_edit, :boolean, required: true

  @doc "The Release's values, where each came from, and their locks."
  def release_values(assigns) do
    ~H"""
    <section :if={@release.tracks != []} id="release-values" class="space-y-1">
      <div class="flex items-center gap-2 pt-2">
        <h2 class="text-sm font-semibold text-subtle">Values</h2>
        <span :if={Enum.all?(@rows, & &1.lock)} id="release-locked" class="badge badge-sm">
          <.icon name="hero-lock-closed" class="size-3" /> Locked
        </span>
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
        <dt class="text-muted">{label}</dt>
        <dd class="font-medium">{value}</dd>
      </div>
    </dl>
    """
  end

  defp best_first(files), do: FileType.best_first(files)

  defp total_length(tracks) do
    tracks |> Enum.map(&(&1.recording.length_ms || 0)) |> Enum.sum()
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

  # The latest Tag Change: live while it's written, then its outcome.
  def change_status(assigns) do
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
  defp undo_path(%{kind: :move} = change), do: ~p"/tags/changes/#{change.id}?undo=1"

  defp undo_path(change),
    do: ~p"/releases/#{change.release_id}/revert?undo=#{change.id}"
end
