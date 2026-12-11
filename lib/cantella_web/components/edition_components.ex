defmodule CantellaWeb.EditionComponents do
  @moduledoc "Choosing which of a source's releases a Release is, for any source."
  use CantellaWeb, :html

  alias Cantella.{Discogs, Editions, MusicBrainz}

  attr :id, :string, required: true
  attr :release, :any, required: true
  attr :source, :string, required: true, doc: ~s("discogs" or "musicbrainz")
  attr :search, :any, required: true, doc: "the Release's Editions.Search there, or nil"
  attr :title, :boolean, default: true, doc: "ask which edition this is"
  attr :heading, :boolean, default: true, doc: "false when the page gives the Release its own"

  @doc """
  A Release's edition Candidates, each with the Edition details it agrees
  and disagrees with, plus None of these, Search again and paste a link.
  """
  def edition_picker(assigns) do
    {good, weak} = split_likely(assigns.search)
    assigns = assign(assigns, shown: 3, good: good, weak: weak)

    ~H"""
    <section id={@id} class="space-y-3 panel">
      <h2 :if={@heading and @title} class="text-sm font-semibold">
        Which edition is this on {Editions.source_name(@source)}?
      </h2>
      <h2 :if={@heading and !@title} class="font-semibold">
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

      <p
        :if={
          @search && @search.searched_at && !@search.dismissed_at && @search.candidates != [] &&
            @good == []
        }
        id={"#{@id}-unlikely"}
        class="text-sm text-muted"
      >
        Cantella can't tell which edition this is, and nothing {Editions.source_name(@source)} lists
        looks like a likely match, so it hasn't matched one. That's fine: you don't have to pick
        one, and it won't guess.
      </p>

      <ul :if={@good != []} class="space-y-2">
        <.candidate_row
          :for={candidate <- Enum.take(@good, @shown)}
          candidate={candidate}
          release={@release}
          source={@source}
        />
      </ul>
      <details
        :if={length(@good) > @shown or @weak != []}
        id={"#{@id}-more"}
        class="text-sm"
      >
        <summary class="cursor-pointer text-muted">
          Show {length(@good) - min(length(@good), @shown) + length(@weak)} unlikely matches
        </summary>
        <ul class="mt-2 space-y-2">
          <.candidate_row
            :for={candidate <- Enum.drop(@good, @shown) ++ @weak}
            candidate={candidate}
            release={@release}
            source={@source}
          />
        </ul>
      </details>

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
          {if @search.candidates == [], do: "Skip this one", else: "None of these are right"}
        </button>
        <form id={"#{@id}-search-form"} phx-submit="edition-search" class="join">
          <input type="hidden" name="release" value={@release.id} />
          <input type="hidden" name="source" value={@source} />
          <span class="join-item flex items-center bg-base-200 px-2 text-xs text-muted">
            Not it? Search
          </span>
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
          <span class="join-item flex items-center bg-base-200 px-2 text-xs text-muted">
            Know which? Paste its link
          </span>
          <input
            name="url"
            placeholder={placeholder(@source)}
            class="input input-sm join-item"
            aria-label={"#{Editions.source_name(@source)} release link"}
          />
          <button class="btn btn-sm join-item">Use this link</button>
        </form>
      </div>
    </section>
    """
  end

  attr :candidate, :any, required: true
  attr :release, :any, required: true
  attr :source, :string, required: true

  defp candidate_row(assigns) do
    ~H"""
    <li
      id={"edition-candidate-#{@candidate.id}"}
      class="flex items-start gap-3"
    >
      <img
        :if={@candidate.thumb}
        src={@candidate.thumb}
        alt=""
        class="size-12 shrink-0 rounded object-cover"
        referrerpolicy="no-referrer"
      />
      <div :if={!@candidate.thumb} class="size-12 shrink-0 rounded bg-base-200" />
      <div class="min-w-0 flex-1 text-sm">
        <p>
          <a
            href={release_url(@source, @candidate)}
            target="_blank"
            rel="noopener"
            class="link font-medium"
          >
            {@candidate.title}
          </a>
          <span class="text-xs text-subtle">· {candidate_line(@candidate)}</span>
        </p>
        <.match_badge score={Editions.score(@candidate)} />
        <p class="flex flex-wrap gap-1 pt-0.5">
          <span
            :for={field <- @candidate.agrees}
            class="badge badge-xs badge-success badge-outline gap-1"
            data-agrees={field}
          >
            <.icon name="hero-check" class="size-3" />{agrees(field)}
          </span>
          <span
            :for={field <- @candidate.disagrees}
            class="badge badge-xs badge-warning badge-outline gap-1"
            data-disagrees={field}
          >
            <.icon name="hero-x-mark" class="size-3" />{differs(field)}
          </span>
        </p>
        <.mapping_preview
          :if={
            "recordings" in @candidate.agrees or
              "tracklist" in @candidate.agrees or
              "tracklist" in @candidate.disagrees
          }
          release={@release}
          candidate={@candidate}
        />
        <p
          :if={@candidate.rejection}
          id={"edition-candidate-#{@candidate.id}-rejected"}
          class="text-xs text-warning"
        >
          {if @candidate.rejection == :unlinked,
            do: "You unlinked this before.",
            else: "You chose None of these for this before."}
        </p>
      </div>
      <button
        phx-click="edition-choose"
        phx-value-id={@candidate.id}
        class="btn btn-sm btn-primary shrink-0"
      >
        Yes, this is it
      </button>
    </li>
    """
  end

  attr :score, :any, required: true, doc: "from `Editions.score/1`, or nil"

  @doc "How well a candidate matches, as a percentage and in words."
  def match_badge(%{score: nil} = assigns) do
    ~H"""
    <p class="text-xs text-muted" data-match="none">Not enough details to judge this one.</p>
    """
  end

  def match_badge(assigns) do
    assigns = assign(assigns, :level, Editions.match_level(assigns.score))

    ~H"""
    <p class="pt-0.5">
      <span
        data-match={@score}
        data-level={@level}
        class={[
          "badge badge-sm font-medium",
          @level == :likely && "badge-success",
          @level == :possible && "badge-warning",
          @level == :unlikely && "badge-ghost"
        ]}
        title="How many of the details we can compare agree. A guide, not a promise."
      >
        {@score}% match · {level_words(@level)}
      </span>
    </p>
    """
  end

  defp level_words(:likely), do: "very likely it"
  defp level_words(:possible), do: "possibly it"
  defp level_words(:unlikely), do: "probably not it"

  # The best match first; candidates with nothing to compare last.
  # Ties go to the one with more details that agree.
  defp split_likely(%{searched_at: %DateTime{}, dismissed_at: nil, candidates: [_ | _] = all}) do
    {good, weak} =
      all |> ranked() |> Enum.split_with(&((Editions.score(&1) || 0) >= 50))

    {good, weak}
  end

  defp split_likely(_search), do: {[], []}

  defp ranked(candidates),
    do: Enum.sort_by(candidates, &{-(Editions.score(&1) || -1), -length(&1.agrees)})

  @doc "The best score among a search's candidates, or nil."
  def best_score(%{candidates: candidates, dismissed_at: nil}) when is_list(candidates),
    do:
      candidates
      |> Enum.map(&Editions.score/1)
      |> Enum.reject(&is_nil/1)
      |> Enum.max(fn -> nil end)

  def best_score(_search), do: nil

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

  defp agrees("disc_id"), do: "Same disc (from the rip log)"
  defp agrees("disc_layout"), do: "Nearly the same disc layout (from the rip log)"
  defp agrees("recordings"), do: "Same recordings (matched by sound)"
  defp agrees("tracklist"), do: "Same track titles"
  defp agrees("lengths"), do: "Same track lengths"
  defp agrees("catalog_number"), do: "Same catalogue number"
  defp agrees("tracks"), do: "Same number of tracks"
  defp agrees("media"), do: "Same format"
  defp agrees(field), do: "Same #{String.downcase(detail_label(field))}"

  defp differs("tracklist"), do: "Different track titles"
  defp differs("lengths"), do: "Different track lengths"
  defp differs("catalog_number"), do: "Different catalogue number"
  defp differs("tracks"), do: "Different number of tracks"
  defp differs("media"), do: "Different format"
  defp differs(field), do: "Different #{String.downcase(detail_label(field))}"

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
