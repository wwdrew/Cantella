defmodule CantellaWeb.SuggestionComponents do
  @moduledoc "Suggested values and grouping suggestions, as Release pages show them."
  use CantellaWeb, :html

  import CantellaWeb.CatalogueComponents, only: [edition_line: 1]

  alias Cantella.{Suggestions, Tagging}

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
    # What's being previewed stays ticked.
    assigns = assign(assigns, :wanted, String.split(assigns.preview || "", ",", trim: true))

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

      <.form for={%{}} id={"#{@id}-form"} phx-submit="suggestions-preview" class="space-y-1">
        <input type="hidden" name="release" value={@release.id} />
        <div
          :for={s <- @suggestions}
          id={"#{@id}-#{s.field}"}
          data-kind={s.kind}
          class="flex flex-wrap items-center gap-2 text-sm"
        >
          <%= if s.kind == :conflict do %>
            <span class="w-[calc(9rem+1.5rem)] shrink-0 capitalize text-subtle">
              {label(s.field)}
            </span>
            <span :if={s.ours} class="font-medium">{shown(s.field, s.ours)}</span>
            <span class="text-faint">
              {if s.ours, do: "· the sources disagree:", else: "the sources disagree:"}
            </span>
            <label
              :for={option <- s.options}
              class="flex items-center gap-1"
              data-option={Enum.join(option.sources, ",")}
            >
              <input
                type="radio"
                name={"choose[#{s.field}]"}
                value={hd(option.sources)}
                checked={"#{s.field}:#{hd(option.sources)}" in @wanted}
                class="radio radio-xs"
              />
              <span class="font-medium">{shown(s.field, option.value)}</span>
              <span class="text-xs text-faint">({sources(option.sources)})</span>
            </label>
          <% else %>
            <label class="flex items-center gap-2">
              <input
                type="checkbox"
                name="use[]"
                value={s.field}
                checked={ticked?(@preview, @wanted, s.field, s.kind)}
                class="checkbox checkbox-sm"
              />
              <span class="w-36 shrink-0 capitalize text-subtle">
                {label(s.field)}
              </span>
            </label>
            <%= if s.kind == :gap do %>
              <span>
                <span class="text-faint">add</span>
                <span class="font-medium">{shown(s.field, s.theirs)}</span>
              </span>
            <% else %>
              <span>
                <span class="font-medium">{shown(s.field, s.ours)}</span>
                <span class="text-faint">· {sources(s.sources)} says</span>
                <span class="font-medium">{shown(s.field, s.theirs)}</span>
              </span>
            <% end %>
          <% end %>
          <button
            :if={s.kind != :gap}
            type="button"
            phx-click="suggestions-keep"
            phx-value-release={@release.id}
            phx-value-field={s.field}
            class="btn btn-xs btn-ghost"
          >
            Keep mine
          </button>
          <span :if={s.kind != :conflict} class="text-xs text-faint">
            from {sources(s.sources)}
          </span>
        </div>
        <div
          :for={%{track: track, changes: changes} <- @tracks}
          id={"#{@id}-track-#{track.id}"}
          class="pt-2"
        >
          <p class="text-xs font-semibold text-subtle">
            {track_place(track)} {track.title}
          </p>
          <.suggestion_row
            :for={s <- changes}
            preview={@preview}
            wanted={@wanted}
            id={"#{@id}-track-#{track.id}-#{s.field}"}
            release={@release}
            suggestion={s}
            name={s.key}
          />
        </div>
        <button id={"#{@id}-preview"} class="btn btn-sm btn-primary mt-2">
          Preview writing the ticked ones
        </button>
      </.form>
      <%!-- The preview opens here, under what was ticked. --%>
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
          <dt class="w-36 shrink-0 capitalize text-subtle">{label(d.field)}</dt>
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

  attr :id, :string, required: true
  attr :release, :any, required: true
  attr :suggestion, :map, required: true
  attr :name, :string, required: true, doc: "what the form sends for it"
  attr :preview, :string, default: nil
  attr :wanted, :list, default: []

  # One Track's Suggested value: a gap or difference to tick, or a
  # conflict to pick a source's value from.
  defp suggestion_row(assigns) do
    ~H"""
    <div id={@id} data-kind={@suggestion.kind} class="flex flex-wrap items-center gap-2 pl-4 text-sm">
      <%= if @suggestion.kind == :conflict do %>
        <span class="w-32 shrink-0 capitalize text-subtle">{label(@suggestion.field)}</span>
        <span :if={@suggestion.ours} class="font-medium">
          {shown(@suggestion.field, @suggestion.ours)}
        </span>
        <span class="text-faint">the sources disagree:</span>
        <label
          :for={option <- @suggestion.options}
          class="flex items-center gap-1"
          data-option={Enum.join(option.sources, ",")}
        >
          <input
            type="radio"
            name={"choose[#{@name}]"}
            value={hd(option.sources)}
            checked={"#{@name}:#{hd(option.sources)}" in @wanted}
            class="radio radio-xs"
          />
          <span class="font-medium">{shown(@suggestion.field, option.value)}</span>
          <span class="text-xs text-faint">({sources(option.sources)})</span>
        </label>
      <% else %>
        <label class="flex items-center gap-2">
          <input
            type="checkbox"
            name="use[]"
            value={@name}
            checked={ticked?(@preview, @wanted, @name, @suggestion.kind)}
            class="checkbox checkbox-sm"
          />
          <span class="w-32 shrink-0 capitalize text-subtle">
            {label(@suggestion.field)}
          </span>
        </label>
        <span :if={@suggestion.kind == :gap}>
          <span class="text-faint">add</span>
          <span class="font-medium">{shown(@suggestion.field, @suggestion.theirs)}</span>
        </span>
        <span :if={@suggestion.kind == :differs}>
          <span class="font-medium">{shown(@suggestion.field, @suggestion.ours)}</span>
          <span class="text-faint">· {sources(@suggestion.sources)} says</span>
          <span class="font-medium">{shown(@suggestion.field, @suggestion.theirs)}</span>
        </span>
      <% end %>
      <button
        :if={@suggestion.kind != :gap}
        type="button"
        phx-click="suggestions-keep"
        phx-value-release={@release.id}
        phx-value-field={@name}
        class="btn btn-xs btn-ghost"
      >
        Keep mine
      </button>
      <span :if={@suggestion.kind != :conflict} class="text-xs text-faint">
        from {sources(@suggestion.sources)}
      </span>
    </div>
    """
  end

  # Gaps start ticked; once previewing, what's ticked is what's previewed.
  defp ticked?(nil, _wanted, _name, kind), do: kind == :gap
  defp ticked?(_preview, wanted, name, _kind), do: to_string(name) in wanted

  defp track_place(%{track_number: nil}), do: nil
  defp track_place(%{disc_number: disc, track_number: n}) when disc > 1, do: "#{disc}-#{n}"
  defp track_place(%{track_number: n}), do: "#{n}."

  defp label(:track_ids), do: "track IDs"
  defp label(field), do: Tagging.label(field)

  defp shown(field, value), do: Tagging.shown(field, value)

  defp sources(sources), do: Enum.map_join(sources, " and ", &Suggestions.source_name/1)

  @doc """
  Handles the events these components send, for any page: `{:preview,
  release_id, wanted}` to show the preview, or `{kind, message}` to flash.
  The page passes `wanted` back as `preview`, and hears `{:preview_closed,
  message}` when it's written or cancelled.
  """
  def handle_suggestion_event("suggestions-preview", %{"release" => id} = params, _scope) do
    chosen =
      for {field, source} <- params["choose"] || %{}, source != "", do: "#{field}:#{source}"

    case (params["use"] || []) ++ chosen do
      [] -> {:error, "Tick the values to write first."}
      wanted -> {:preview, id, Enum.join(wanted, ",")}
    end
  end

  def handle_suggestion_event("suggestions-keep", %{"release" => id, "field" => field}, scope) do
    field =
      if String.starts_with?(field, "track:"),
        do: field,
        else: Enum.find(Suggestions.fields(), &(to_string(&1) == field))

    result(
      field && Suggestions.keep(scope, id, field),
      "Kept yours. It won't be suggested again."
    )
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

  defp result(:ok, message), do: {:info, message}
  defp result({:error, :unauthorized}, _), do: {:error, "You can't change this."}
  defp result(_, _), do: {:error, "That didn't work. Try again."}
end
