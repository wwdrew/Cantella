defmodule CantellaWeb.SuggestionComponents do
  @moduledoc "Suggested values and grouping suggestions, as Release pages show them."
  use CantellaWeb, :html

  import CantellaWeb.CatalogueComponents, only: [edition_line: 1]

  # Gaps that are only codes.
  @id_fields [
    :discogs_release_id,
    :discogs_master_id,
    :release_mbid,
    :release_group_mbid,
    :album_artist_mbid,
    :track_ids
  ]

  alias Cantella.{Suggestions, Tagging}

  # Every row uses the same columns, so they read downwards: tick, tag,
  # yours, the new value, who says so, Keep mine.
  @columns "grid grid-cols-[1.25rem_9rem_minmax(0,1fr)_minmax(0,1.4fr)_minmax(0,11rem)_5rem] gap-x-3"

  attr :id, :string, required: true
  attr :release, :any, required: true
  attr :suggestions, :list, required: true
  attr :title, :boolean, default: true, doc: "name the Release as a heading"
  attr :heading, :boolean, default: true, doc: "false when the page gives the Release its own"
  attr :tracks, :list, default: [], doc: "what sources say of each Track"
  attr :scope, :any, required: true
  attr :preview, :string, default: nil, doc: "what's being previewed, if anything"

  @doc """
  A Release's Suggested values: tick the ones to take and preview writing
  them, or keep the file's value over a difference.
  """
  def suggested_values(assigns) do
    {gaps, differs} = Enum.split_with(assigns.suggestions, &(&1.kind == :gap))
    {ids, gaps} = Enum.split_with(gaps, &(&1.field in @id_fields))

    # What differs, by how much it matters: what the album is, then details,
    # then wording.
    by_level = Enum.group_by(differs, &Cantella.Severity.field_level(&1.field))

    assigns =
      assign(assigns,
        gaps: gaps,
        ids: ids,
        differs: differs,
        identity: by_level[:wrong] || [],
        details: by_level[:differs] || [],
        wording: by_level[:note] || [],
        track_rows: track_rows(assigns.tracks),
        columns: @columns,
        # What's being previewed stays ticked.
        wanted: String.split(assigns.preview || "", ",", trim: true)
      )

    ~H"""
    <section id={@id} class="space-y-2 panel">
      <h2 :if={@heading and @title} class="text-sm font-semibold">Suggested values</h2>
      <h2 :if={@heading and !@title} class="font-semibold">
        <.link navigate={~p"/releases/#{@release.id}"} class="hover:underline">
          {@release.title}
        </.link>
        <span class="text-xs font-normal text-muted">
          · {(@release.artist && @release.artist.name) || "Unknown artist"} · {edition_line(@release)}
        </span>
      </h2>

      <.form
        for={%{}}
        id={"#{@id}-form"}
        phx-submit="suggestions-preview"
        class={["space-y-3", @preview && "hidden"]}
      >
        <input type="hidden" name="release" value={@release.id} />

        <div
          class={[@columns, "border-b border-base-300 pb-1 text-xs text-faint"]}
          aria-hidden="true"
        >
          <span></span>
          <span>Tag</span>
          <span>In your files</span>
          <span>New value</span>
          <span>From</span>
          <span></span>
        </div>

        <.dates_note :if={dated?(@differs ++ @gaps)} />

        <div :if={@identity != []} id={"#{@id}-identity"} class="space-y-1">
          <.group_title>
            Would change what the album is · check these first, tick to replace yours
          </.group_title>
          <.value_row
            :for={s <- @identity}
            id={"#{@id}-#{s.field}"}
            release={@release}
            suggestion={s}
            names={[to_string(s.field)]}
            preview={@preview}
            wanted={@wanted}
          />
        </div>

        <div :if={@details != []} id={"#{@id}-details"} class="space-y-1">
          <.group_title>Details that differ from your files · tick to replace yours</.group_title>
          <.value_row
            :for={s <- @details}
            id={"#{@id}-#{s.field}"}
            release={@release}
            suggestion={s}
            names={[to_string(s.field)]}
            preview={@preview}
            wanted={@wanted}
          />
        </div>

        <div :if={@wording != []} id={"#{@id}-wording"} class="space-y-1">
          <.group_title>Small differences · tick to replace yours</.group_title>
          <.value_row
            :for={s <- @wording}
            id={"#{@id}-#{s.field}"}
            release={@release}
            suggestion={s}
            names={[to_string(s.field)]}
            preview={@preview}
            wanted={@wanted}
          />
        </div>

        <div :if={@gaps != []} class="space-y-1">
          <.group_title>Missing from your files · will be added</.group_title>
          <.value_row
            :for={s <- @gaps}
            id={"#{@id}-#{s.field}"}
            release={@release}
            suggestion={s}
            names={[to_string(s.field)]}
            preview={@preview}
            wanted={@wanted}
          />
        </div>

        <%!-- Long codes nobody reads: ticked, and out of the way. --%>
        <details :if={@ids != []} id={"#{@id}-ids"} class="text-sm">
          <summary class="cursor-pointer text-muted">
            {ngettext(
              "1 catalogue ID will be added",
              "%{count} catalogue IDs will be added",
              length(@ids)
            )}
          </summary>
          <div class="mt-1 space-y-1">
            <.value_row
              :for={s <- @ids}
              id={"#{@id}-#{s.field}"}
              release={@release}
              suggestion={s}
              names={[to_string(s.field)]}
              preview={@preview}
              wanted={@wanted}
            />
          </div>
        </details>

        <div :if={@track_rows != []} class="space-y-1">
          <.group_title>Tracks</.group_title>
          <.value_row
            :for={row <- @track_rows}
            id={"#{@id}-track-#{hd(row.tracks).id}-#{row.suggestion.field}"}
            release={@release}
            suggestion={row.suggestion}
            names={row.names}
            tracks={row.tracks}
            preview={@preview}
            wanted={@wanted}
          />
        </div>

        <button id={"#{@id}-preview"} class="btn btn-sm btn-primary">
          Preview writing the ticked ones
        </button>
      </.form>
      <%!-- The preview takes the place of the ticks (they're kept, just hidden). --%>
      <div :if={@preview} id={"#{@id}-preview-panel"}>
        <.live_component
          module={CantellaWeb.Catalogue.ReleaseEditorComponent}
          id={"preview-#{@release.id}"}
          scope={@scope}
          release_id={@release.id}
          use={@preview}
          put_back={nil}
          focus_track={nil}
          inline
        />
      </div>
    </section>
    """
  end

  # Tracks that would change the same way share a line: twelve identical
  # lines say no more than one. A disagreement between sources is picked
  # track by track.
  defp track_rows(tracks) do
    changes = for %{track: track, changes: changes} <- tracks, s <- changes, do: {track, s}

    grouped =
      Enum.group_by(changes, fn
        {_track, %{kind: :conflict} = s} -> s.key
        {_track, s} -> {s.field, s.kind, s.ours, s.theirs, s.sources}
      end)

    changes
    |> Enum.map(fn
      {_track, %{kind: :conflict} = s} -> s.key
      {_track, s} -> {s.field, s.kind, s.ours, s.theirs, s.sources}
    end)
    |> Enum.uniq()
    |> Enum.map(fn key ->
      [{_, suggestion} | _] = same = Map.fetch!(grouped, key)

      %{
        suggestion: suggestion,
        names: Enum.map(same, fn {_track, s} -> s.key end),
        tracks: Enum.map(same, &elem(&1, 0))
      }
    end)
  end

  slot :inner_block, required: true

  defp group_title(assigns) do
    ~H"""
    <p class="text-xs font-semibold uppercase tracking-wider text-faint">
      {render_slot(@inner_block)}
    </p>
    """
  end

  attr :id, :string, required: true
  attr :release, :any, required: true
  attr :suggestion, :map, required: true
  attr :names, :list, required: true, doc: "what the form sends: one per track changed"
  attr :tracks, :list, default: []
  attr :preview, :string, default: nil
  attr :wanted, :list, default: []

  # One value to take: tick it, or pick a source when they disagree.
  defp value_row(assigns) do
    assigns = assign(assigns, name: Enum.join(assigns.names, ","), columns: @columns)

    ~H"""
    <div id={@id} data-kind={@suggestion.kind} class={[@columns, "items-start text-sm"]}>
      <input
        :if={@suggestion.kind != :conflict}
        type="checkbox"
        name="use[]"
        value={@name}
        checked={ticked?(@preview, @wanted, @names, @suggestion.kind)}
        class="checkbox checkbox-sm"
        aria-label={label(@suggestion.field)}
      />
      <span :if={@suggestion.kind == :conflict}></span>

      <span class="min-w-0 text-subtle">
        <span class="capitalize"><.field_name field={@suggestion.field} /></span>
        <span :if={@tracks != []} class="block text-xs text-faint" title={track_names(@tracks)}>
          {which_tracks(@tracks)}
        </span>
      </span>

      <span class="min-w-0 break-words text-muted">
        <%= if shown(@suggestion.field, @suggestion[:ours]) do %>
          <.value field={@suggestion.field} value={@suggestion.ours} plain />
        <% else %>
          <span class="text-faint">—</span>
        <% end %>
      </span>

      <%= if @suggestion.kind == :conflict do %>
        <span class="col-span-2 flex min-w-0 flex-col gap-1">
          <span class="text-xs text-faint">The sources disagree. Pick one:</span>
          <label
            :for={option <- @suggestion.options}
            class="flex flex-wrap items-center gap-2"
            data-option={Enum.join(option.sources, ",")}
          >
            <input
              type="radio"
              name={"choose[#{@name}]"}
              value={hd(option.sources)}
              checked={"#{@name}:#{hd(option.sources)}" in @wanted}
              class="radio radio-xs"
            />
            <.value field={@suggestion.field} value={option.value} />
            <span class="text-xs text-faint">{sources(option.sources)}</span>
          </label>
        </span>
      <% else %>
        <span class="min-w-0 break-words">
          <.value field={@suggestion.field} value={@suggestion.theirs} />
          <span
            :if={
              @suggestion.kind == :differs and
                capitals_only?(@suggestion.field, @suggestion.ours, @suggestion.theirs)
            }
            class="block text-xs text-faint"
          >
            only the capitals differ
          </span>
        </span>
        <span class="min-w-0 text-xs leading-5 text-faint">{sources(@suggestion.sources)}</span>
      <% end %>

      <span class="text-right">
        <button
          :if={@suggestion.kind != :gap}
          type="button"
          phx-click="suggestions-keep"
          phx-value-release={@release.id}
          phx-value-field={@name}
          class="btn btn-xs btn-ghost whitespace-nowrap"
        >
          Keep mine
        </button>
      </span>
    </div>
    """
  end

  attr :field, :atom, required: true
  attr :value, :any, required: true
  attr :plain, :boolean, default: false

  # A UUID shows its start; the whole of it is on hover.
  defp value(assigns) do
    assigns = assign(assigns, :text, shown(assigns.field, assigns.value))

    ~H"""
    <span class={[!@plain && "font-medium", uuid?(@text) && "font-mono text-xs"]} title={@text}>
      {short(@text)}
    </span>
    """
  end

  defp which_tracks([track]), do: String.trim("#{track_place(track)} #{track.title}")
  defp which_tracks(tracks), do: "#{length(tracks)} tracks"

  defp track_names(tracks), do: Enum.map_join(tracks, "\n", &which_tracks([&1]))

  defp capitals_only?(_field, ours, theirs) when is_binary(ours) and is_binary(theirs),
    do: ours != theirs and String.downcase(ours) == String.downcase(theirs)

  defp capitals_only?(_field, _ours, _theirs), do: false

  attr :id, :string, required: true
  attr :differences, :list, required: true

  @doc """
  Where the sources disagree with each other (ADR-0015): what the deciding
  source holds, and what the other holds instead. For reading only; the
  deciding source's value is the one suggested.
  """
  def sources_differ(assigns) do
    ~H"""
    <details id={@id} class="panel text-sm">
      <summary class="cursor-pointer font-semibold">
        Sources differ
        <span class="font-normal text-subtle">
          · {ngettext("1 field", "%{count} fields", length(@differences))}, for reference
        </span>
      </summary>
      <p class="mt-2 text-xs text-subtle">
        The Main source's value is the one suggested, except where you've locked your own. Change the Main source in Settings → Metadata rules.
      </p>
      <dl class="mt-2 space-y-1">
        <div :for={d <- @differences} id={"#{@id}-#{d.field}"} class="flex flex-wrap gap-x-2">
          <dt class="w-36 shrink-0 capitalize text-subtle"><.field_name field={d.field} /></dt>
          <dd>
            <%= if d.sources == :yours do %>
              <span class="font-medium">{d.value || "empty"}</span>
              <span class="badge badge-xs" data-yours>
                <.icon name="hero-lock-closed" class="size-3" /> your value
              </span>
            <% else %>
              <span class="font-medium">{shown(d.field, d.value)}</span>
              <span class="text-xs text-faint">({sources(d.sources)})</span>
            <% end %>
            <span :for={other <- d.others} data-other={Enum.join(other.sources, ",")}>
              <span class="text-faint">· {sources(other.sources)} says</span>
              <span class="font-medium">{shown(d.field, other.value)}</span>
            </span>
          </dd>
        </div>
      </dl>
    </details>
    """
  end

  attr :id, :string, required: true
  attr :pair, :map, required: true

  @doc "Two Releases linked sources list as one album: group them, or keep them apart."
  def grouping_suggestion(assigns) do
    {a, b} = assigns.pair.releases
    assigns = assign(assigns, a: a, b: b)

    ~H"""
    <div id={@id} class="alert text-sm">
      <.icon name="hero-square-2-stack" class="size-5" />
      <span>
        {sources(@pair.sources)} {if length(@pair.sources) == 1, do: "lists", else: "list"}
        <.link navigate={~p"/releases/#{@a.id}"} class="link">{@a.title}</.link>
        ({edition_line(@a)}) and
        <.link navigate={~p"/releases/#{@b.id}"} class="link">{@b.title}</.link>
        ({edition_line(@b)}) as the same album. Group them?
      </span>
      <span class="flex gap-1">
        <button
          type="button"
          phx-click="suggestions-group"
          phx-value-release={@a.id}
          phx-value-other={@b.id}
          phx-value-same="true"
          class="btn btn-xs"
        >
          Group them
        </button>
        <button
          type="button"
          phx-click="suggestions-group"
          phx-value-release={@a.id}
          phx-value-other={@b.id}
          phx-value-same="false"
          class="btn btn-xs btn-ghost"
        >
          Not the same album
        </button>
      </span>
    </div>
    """
  end

  # Gaps start ticked; once previewing, what's ticked is what's previewed.
  defp ticked?(nil, _wanted, _names, kind), do: kind == :gap
  defp ticked?(_preview, wanted, names, _kind), do: Enum.all?(names, &(&1 in wanted))

  defp track_place(%{track_number: nil}), do: nil
  defp track_place(%{disc_number: disc, track_number: n}) when disc > 1, do: "#{disc}-#{n}"
  defp track_place(%{track_number: n}), do: "#{n}."

  defp field_name(%{field: :track_ids} = assigns), do: ~H"track IDs"
  defp field_name(assigns), do: ~H"<.tag_name field={@field} />"

  defp dated?(suggestions), do: Enum.any?(suggestions, &(&1.field in [:date, :original_date]))

  defp label(:track_ids), do: "track IDs"
  defp label(field), do: Tagging.label(field)

  defp shown(field, value), do: Tagging.shown(field, value)

  defp sources(sources), do: Enum.map_join(sources, " and ", &Suggestions.source_name/1)

  @doc """
  Whether a tag value is a long code, to be shown short.
  """
  def uuid?(text),
    do: is_binary(text) and text =~ ~r/^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i

  @doc "A value as a list shows it: a long code by its start."
  def short(text), do: if(uuid?(text), do: String.slice(text, 0, 8) <> "…", else: text)

  @doc """
  Handles the events these components send, for any page: `{:preview,
  release_id, wanted}` to show the preview, or `{kind, message}` to flash.
  The page passes `wanted` back as `preview`, and hears `{:preview_closed,
  message}` when it's written or cancelled.
  """
  def handle_suggestion_event("suggestions-preview", %{"release" => id} = params, _scope) do
    # A line can stand for several tracks: "a,b".
    chosen =
      for {names, source} <- params["choose"] || %{},
          source != "",
          name <- String.split(names, ","),
          do: "#{name}:#{source}"

    case (params["use"] || []) ++ chosen do
      [] -> {:error, "Tick the values to write first."}
      wanted -> {:preview, id, Enum.join(wanted, ",")}
    end
  end

  def handle_suggestion_event("suggestions-keep", %{"release" => id, "field" => names}, scope) do
    names
    |> String.split(",")
    |> Enum.reduce_while(:ok, fn name, :ok ->
      case keep(scope, id, name) do
        :ok -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
    |> result("Kept yours. It won't be suggested again.")
  end

  def handle_suggestion_event(
        "suggestions-group",
        %{"release" => id, "other" => other, "same" => same},
        scope
      ) do
    result(
      Suggestions.group(scope, id, other, same == "true"),
      if(same == "true", do: "Grouped.", else: "Kept apart.")
    )
  end

  defp keep(scope, id, "track:" <> _ = key), do: Suggestions.keep(scope, id, key)

  defp keep(scope, id, name) do
    case Enum.find(Suggestions.fields(), &(to_string(&1) == name)) do
      nil -> :error
      field -> Suggestions.keep(scope, id, field)
    end
  end

  defp result(:ok, message), do: {:info, message}
  defp result({:error, :unauthorized}, _), do: {:error, "You can't change this."}
  defp result(_, _), do: {:error, "That didn't work. Try again."}
end
