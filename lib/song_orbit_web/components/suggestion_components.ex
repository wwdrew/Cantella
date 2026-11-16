defmodule SongOrbitWeb.SuggestionComponents do
  @moduledoc "Suggested values and grouping suggestions, as Release pages show them."
  use SongOrbitWeb, :html

  import SongOrbitWeb.CatalogueComponents, only: [edition_line: 1]

  alias SongOrbit.{Suggestions, Tagging}

  attr :id, :string, required: true
  attr :release, :any, required: true
  attr :suggestions, :list, required: true
  attr :title, :boolean, default: true, doc: "name the Release as a heading"

  @doc """
  A Release's Suggested values: tick the ones to take and preview writing
  them, or keep the file's value over a difference.
  """
  def suggested_values(assigns) do
    ~H"""
    <section id={@id} class="space-y-2 rounded-box border border-base-300 p-4">
      <h2 :if={@title} class="text-sm font-semibold">Suggested values</h2>
      <h2 :if={!@title} class="font-semibold">
        <.link navigate={~p"/releases/#{@release.id}"} class="hover:underline">
          {@release.title}
        </.link>
        <span class="text-xs font-normal text-base-content/60">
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
            <span class="w-[calc(9rem+1.5rem)] shrink-0 capitalize text-base-content/70">
              {label(s.field)}
            </span>
            <span :if={s.ours} class="font-medium">{s.ours}</span>
            <span class="text-base-content/50">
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
                class="radio radio-xs"
              />
              <span class="font-medium">{option.value}</span>
              <span class="text-xs text-base-content/50">({sources(option.sources)})</span>
            </label>
          <% else %>
            <label class="flex items-center gap-2">
              <input
                type="checkbox"
                name="use[]"
                value={s.field}
                checked={s.kind == :gap}
                class="checkbox checkbox-sm"
              />
              <span class="w-36 shrink-0 capitalize text-base-content/70">
                {label(s.field)}
              </span>
            </label>
            <%= if s.kind == :gap do %>
              <span>
                <span class="text-base-content/50">add</span>
                <span class="font-medium">{s.theirs}</span>
              </span>
            <% else %>
              <span>
                <span class="font-medium">{s.ours}</span>
                <span class="text-base-content/50">· {sources(s.sources)} says</span>
                <span class="font-medium">{s.theirs}</span>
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
          <span :if={s.kind != :conflict} class="text-xs text-base-content/50">
            from {sources(s.sources)}
          </span>
        </div>
        <button id={"#{@id}-preview"} class="btn btn-sm mt-2">Preview writing these</button>
      </.form>
    </section>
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

  defp label(:track_ids), do: "track IDs"
  defp label(field), do: Tagging.label(field)

  defp sources(sources), do: Enum.map_join(sources, " and ", &Suggestions.source_name/1)

  @doc """
  Handles the events these components send, for any page: `{:navigate,
  path}` to the preview, or `{kind, message}` to flash.
  """
  def handle_suggestion_event("suggestions-preview", %{"release" => id} = params, _scope) do
    chosen =
      for {field, source} <- params["choose"] || %{}, source != "", do: "#{field}:#{source}"

    case (params["use"] || []) ++ chosen do
      [] -> {:error, "Tick the values to write first."}
      wanted -> {:navigate, ~p"/releases/#{id}/edit?#{[use: Enum.join(wanted, ",")]}"}
    end
  end

  def handle_suggestion_event("suggestions-keep", %{"release" => id, "field" => field}, scope) do
    field = Enum.find(Suggestions.fields(), &(to_string(&1) == field))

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
