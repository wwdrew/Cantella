defmodule CantellaWeb.EditionComponents do
  @moduledoc "Choosing which of a source's releases a Release is, for any source."
  use CantellaWeb, :html

  alias Cantella.{Discogs, Editions, MusicBrainz}

  attr :id, :string, required: true
  attr :release, :any, required: true
  attr :source, :string, required: true, doc: ~s("discogs" or "musicbrainz")
  attr :search, :any, required: true, doc: "the Release's Editions.Search there, or nil"
  attr :title, :boolean, default: true, doc: "ask which edition this is"

  @doc """
  A Release's edition Candidates, each with the Edition details it agrees
  and disagrees with, plus None of these, Search again and paste a link.
  """
  def edition_picker(assigns) do
    ~H"""
    <section id={@id} class="space-y-3 panel">
      <h2 :if={@title} class="text-sm font-semibold">
        Which edition is this on {Editions.source_name(@source)}?
      </h2>
      <h2 :if={!@title} class="font-semibold">
        <.link navigate={~p"/releases/#{@release.id}"} class="hover:underline">
          {@release.title}
        </.link>
        <span class="text-xs font-normal text-muted">
          · {(@release.artist && @release.artist.name) || "Unknown artist"} · {CantellaWeb.CatalogueComponents.edition_line(
            @release
          )}
        </span>
      </h2>

      <p
        :if={@search && is_nil(@search.searched_at)}
        id={"#{@id}-searching"}
        class="text-sm text-muted"
      >
        <span class="loading loading-spinner loading-xs" />
        Looking on {Editions.source_name(@source)}…
      </p>

      <p
        :if={@search && @search.searched_at && (@search.candidates == [] or @search.dismissed_at)}
        id={"#{@id}-none"}
        class="text-sm text-muted"
      >
        {none_message(@search, @source)} Search again or paste a link.
      </p>

      <ul
        :if={@search && @search.searched_at && !@search.dismissed_at && @search.candidates != []}
        class="space-y-2"
      >
        <li
          :for={candidate <- @search.candidates}
          id={"edition-candidate-#{candidate.id}"}
          class="flex items-start gap-3"
        >
          <img
            :if={candidate.thumb}
            src={candidate.thumb}
            alt=""
            class="size-12 shrink-0 rounded object-cover"
            referrerpolicy="no-referrer"
          />
          <div :if={!candidate.thumb} class="size-12 shrink-0 rounded bg-base-200" />
          <div class="min-w-0 flex-1 text-sm">
            <p>
              <a
                href={release_url(@source, candidate)}
                target="_blank"
                rel="noopener"
                class="link font-medium"
              >
                {candidate.title}
              </a>
              <span class="text-xs text-subtle">· {candidate_line(candidate)}</span>
            </p>
            <p class="flex flex-wrap gap-1 pt-0.5">
              <span
                :for={field <- candidate.agrees}
                class="badge badge-xs badge-success badge-outline"
                data-agrees={field}
              >
                {agrees(field)}
              </span>
              <span
                :for={field <- candidate.disagrees}
                class="badge badge-xs badge-warning badge-outline"
                data-disagrees={field}
              >
                {detail_label(field)} differs
              </span>
            </p>
            <.mapping_preview
              :if={
                "recordings" in candidate.agrees or
                  "tracklist" in candidate.agrees or
                  "tracklist" in candidate.disagrees
              }
              release={@release}
              candidate={candidate}
            />
            <p
              :if={candidate.rejection}
              id={"edition-candidate-#{candidate.id}-rejected"}
              class="text-xs text-warning"
            >
              {if candidate.rejection == :unlinked,
                do: "You unlinked this before.",
                else: "You chose None of these for this before."}
            </p>
          </div>
          <button phx-click="edition-choose" phx-value-id={candidate.id} class="btn btn-sm">
            This one
          </button>
        </li>
      </ul>

      <div class="flex flex-wrap gap-3">
        <button
          :if={
            @search && @search.searched_at && !@search.dismissed_at &&
              (@search.candidates != [] or @search.outcome == :none)
          }
          id={"#{@id}-dismiss"}
          phx-click="edition-dismiss"
          phx-value-release={@release.id}
          phx-value-source={@source}
          class="btn btn-sm btn-ghost"
        >
          {if @search.candidates == [], do: "Dismiss", else: "None of these"}
        </button>
        <form id={"#{@id}-search-form"} phx-submit="edition-search" class="join">
          <input type="hidden" name="release" value={@release.id} />
          <input type="hidden" name="source" value={@source} />
          <input
            name="query"
            value={search_query(@search, @release)}
            placeholder="Leave blank to search from Edition details"
            class="input input-sm join-item min-w-48"
            aria-label={"Search #{Editions.source_name(@source)} for"}
          />
          <button id={"#{@id}-search"} class="btn btn-sm join-item">Search again</button>
        </form>
        <form id={"#{@id}-add-form"} phx-submit="edition-add" class="join">
          <input type="hidden" name="release" value={@release.id} />
          <input type="hidden" name="source" value={@source} />
          <input
            name="url"
            placeholder={placeholder(@source)}
            class="input input-sm join-item"
            aria-label={"#{Editions.source_name(@source)} release link"}
          />
          <button class="btn btn-sm join-item">Link</button>
        </form>
      </div>
    </section>
    """
  end

  defp none_message(%{dismissed_at: %DateTime{}}, _source),
    do: "None of the suggestions were right."

  defp none_message(%{query: query}, source) when is_binary(query),
    do: "#{Editions.source_name(source)} found nothing for \"#{query}\"."

  defp none_message(_search, source),
    do: "#{Editions.source_name(source)} found nothing for this edition."

  # Prefill free-text when the automatic search found nothing; otherwise
  # leave blank so Search again re-runs from Edition details.
  defp search_query(%{query: query}, _release) when is_binary(query), do: query

  defp search_query(%{outcome: :none}, %{artist: %{name: artist}, title: title})
       when is_binary(artist) and is_binary(title),
       do: "#{artist} #{title}"

  defp search_query(%{outcome: :none}, %{title: title}) when is_binary(title), do: title
  defp search_query(_search, _release), do: ""

  defp candidate_line(candidate) do
    label =
      [Enum.join(candidate.labels, ", "), Enum.join(candidate.catnos, ", ")]
      |> Enum.reject(&(&1 == ""))
      |> Enum.join(" ")

    [
      candidate.year,
      candidate.formats |> Enum.take(3) |> Enum.join(", "),
      label,
      candidate.country,
      candidate.tracks && ngettext("1 track", "%{count} tracks", candidate.tracks)
    ]
    |> Enum.reject(&(&1 in [nil, ""]))
    |> Enum.join(" · ")
  end

  defp mapping_preview(assigns) do
    mapping = Editions.mapping_preview(assigns.release.id, assigns.candidate)
    assigns = assign(assigns, :mapping, mapping)

    ~H"""
    <details
      id={"edition-mapping-#{@candidate.id}"}
      class="mt-1 text-xs text-muted"
      open={@mapping.matched > 0 and @mapping.matched == @mapping.total}
    >
      <summary class="cursor-pointer select-none">
        {mapping_summary(@mapping)}
      </summary>
      <table class="mt-1 w-full table-fixed">
        <tbody>
          <tr :for={row <- @mapping.rows} class="align-top">
            <td class="w-10 tabular-nums text-subtle">{track_place(row.track)}</td>
            <td class="truncate pr-2" title={row.track.title}>{row.track.title}</td>
            <td class="w-36 text-right">
              <span :if={row.by_sound} class="text-success">
                {match_label(@mapping.kind, row)}
              </span>
              <span :if={!row.by_sound} class="text-warning">
                {miss_label(@mapping.kind, row)}
              </span>
            </td>
          </tr>
        </tbody>
      </table>
    </details>
    """
  end

  defp mapping_summary(%{kind: :recordings, matched: matched, total: total}),
    do: "#{matched} of #{total} tracks match by sound"

  defp mapping_summary(%{kind: :tracklist, matched: matched, total: total}),
    do: "#{matched} of #{total} titles match this edition"

  defp track_place(%{disc_number: disc, track_number: n}) when disc > 1 and is_integer(n),
    do: "#{disc}-#{n}"

  defp track_place(%{track_number: n}) when is_integer(n), do: "#{n}."
  defp track_place(_), do: "—"

  defp match_label(:recordings, row), do: place_label(row.place)
  defp match_label(:tracklist, %{theirs_title: title}) when is_binary(title), do: title
  defp match_label(:tracklist, _), do: "same title"

  defp miss_label(:recordings, _), do: "not on this edition"
  defp miss_label(:tracklist, %{theirs_title: title}) when is_binary(title), do: title
  defp miss_label(:tracklist, _), do: "missing / different"

  defp place_label({disc, number}) when disc > 1, do: "disc #{disc} · #{number}"
  defp place_label({_disc, number}), do: "track #{number}"
  defp place_label(_), do: "on this edition"

  defp agrees("recordings"), do: "Same recordings (AcoustID)"
  defp agrees("tracklist"), do: "Tracklist agrees"
  defp agrees("lengths"), do: "Lengths agree"
  defp agrees(field), do: "#{detail_label(field)} agrees"

  defp detail_label("barcode"), do: "Barcode"
  defp detail_label("catalog_number"), do: "Catalogue number"
  defp detail_label("label"), do: "Label"
  defp detail_label("country"), do: "Country"
  defp detail_label("year"), do: "Year"
  defp detail_label("media"), do: "Media"
  defp detail_label("tracks"), do: "Track count"
  defp detail_label("tracklist"), do: "Tracklist"
  defp detail_label("lengths"), do: "Lengths"

  defp release_url("discogs", candidate), do: Discogs.url(candidate)
  defp release_url("musicbrainz", candidate), do: MusicBrainz.url(candidate)

  defp placeholder("discogs"), do: "https://www.discogs.com/release/…"
  defp placeholder("musicbrainz"), do: "https://musicbrainz.org/release/…"

  @doc "Handles the events the edition picker sends, for any page."
  def handle_edition_event("edition-choose", %{"id" => id}, scope),
    do: result(Editions.choose(scope, id), "Linked.")

  def handle_edition_event("edition-dismiss", %{"release" => id, "source" => source}, scope)
      when source in ["discogs", "musicbrainz"] do
    message =
      case Editions.search_for(id, source) do
        %{candidates: []} -> "Dismissed. It won't wait in Needs attention."
        _ -> "None of these, then. They won't be suggested again."
      end

    result(Editions.dismiss(scope, id, source), message)
  end

  def handle_edition_event(
        "edition-search",
        %{"release" => id, "source" => source} = params,
        scope
      )
      when source in ["discogs", "musicbrainz"],
      do:
        result(
          Editions.search_again(scope, id, source, params["query"]),
          "Searching #{Editions.source_name(source)}."
        )

  def handle_edition_event(
        "edition-add",
        %{"release" => id, "url" => url, "source" => "discogs"},
        scope
      ),
      do: result(Discogs.add_release_link(scope, id, url), "Linked to Discogs.")

  def handle_edition_event(
        "edition-add",
        %{"release" => id, "url" => url, "source" => "musicbrainz"},
        scope
      ),
      do: result(MusicBrainz.add_release_link(scope, id, url), "Linked to MusicBrainz.")

  defp result(:ok, message), do: {:info, message}
  defp result({:ok, _}, message), do: {:info, message}
  defp result({:error, :unauthorized}, _), do: {:error, "You can't change this."}
  defp result({:error, message}, _) when is_binary(message), do: {:error, message}
  defp result(_, _), do: {:error, "That didn't work. Try again."}
end
