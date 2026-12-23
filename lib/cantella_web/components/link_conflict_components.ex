defmodule CantellaWeb.LinkConflictComponents do
  @moduledoc """
  A link conflict laid out so nothing needs looking up elsewhere: the
  release's own details beside the two releases in dispute, what each
  gets right and wrong, a verdict in words, and the tracks one by one.
  """
  use CantellaWeb, :html

  alias Cantella.LinkConflicts.Compare
  alias CantellaWeb.Format

  attr :id, :string, required: true
  attr :source, :string, required: true, values: ["discogs", "musicbrainz"]
  attr :row, :map, required: true, doc: "a `Cantella.LinkConflicts` row"
  slot :use_action, doc: "the button that takes the release the tags or rip log name"
  slot :keep_action, doc: "the button that keeps the link in place"

  def conflict_detail(%{row: %{type: "artist"}} = assigns) do
    ~H"""
    <div class="space-y-3 text-sm">
      <section id={"#{@id}-wrong"} class="space-y-1">
        <h4 class="font-semibold">What's wrong</h4>
        <p>{artist_wrong(@row, @source)}</p>
        <p :if={merged?(@row)} id={"#{@id}-merged"} class="text-success">
          {source_name(@source)} has merged these two pages into one artist (“{@row.link.name}” is the
          page it now keeps). They are the same person, so nothing is really in conflict: take the
          page your tags name.
          <span :if={merged_names(@row) != []} id={"#{@id}-merged-names"}>
            That page lists the names {Enum.join(merged_names(@row), ", ")}.
          </span>
        </p>
        <p :if={!merged?(@row) and name_in_other?(@row)} id={"#{@id}-alias"} class="text-success">
          {name_in_other_text(@row)}
        </p>
        <p :if={@row.waiting} id={"#{@id}-waiting"} class="text-muted">
          Reading more details from {source_name(@source)}… this box fills in when they arrive.
        </p>
      </section>

      <section id={"#{@id}-evidence"} class="space-y-2">
        <h4 class="font-semibold">The evidence</h4>
        <p :if={@row.albums != []}>
          <span class="text-muted">Albums by “{@row.name}” in your library:</span>
          {Enum.join(@row.albums, ", ")}.
        </p>
        <div class="grid gap-2 md:grid-cols-2">
          <.artist_profile
            title="Named by your tags"
            source={@source}
            link={@row.link}
          />
          <.artist_profile
            :if={@row.current}
            title="Currently linked"
            source={@source}
            link={@row.current}
          />
        </div>
      </section>

      <section id={"#{@id}-options"} class="space-y-2">
        <h4 class="font-semibold">Your options</h4>
        <p class="text-muted">Nothing is written to your files by this choice. Pick one:</p>
        <div class="grid gap-2 md:grid-cols-2">
          <div class="space-y-1 rounded-box border border-base-300 p-3">
            {render_slot(@use_action)}
            <p class="text-muted">
              Cantella links “{@row.name}” to “{@row.link.name || @row.link.external_id}” instead,
              and turns the other down so it isn't suggested again. Their discography is then read
              from this one.
            </p>
          </div>
          <div :if={@row.current} class="space-y-1 rounded-box border border-base-300 p-3">
            {render_slot(@keep_action)}
            <p class="text-muted">
              Cantella keeps “{@row.current.name || @row.current.external_id}” and turns the tags'
              one down so it isn't suggested again. Your files are not changed.
            </p>
          </div>
        </div>
      </section>
    </div>
    """
  end

  def conflict_detail(assigns) do
    assigns = assign(assigns, :c, assigns.row.compare)

    ~H"""
    <div class="space-y-3 text-sm">
      <section id={"#{@id}-wrong"} class="space-y-1">
        <h4 class="font-semibold">What's wrong</h4>
        <p>{whats_wrong(@row, @c, @source)}</p>
        <p :if={@c.relation == :same_album}>
          Both are “{@row.name}”, so they are most likely two editions (pressings) of the same
          album. Choosing only decides which edition's details Cantella uses: its year, label,
          catalogue number and track list.
        </p>
        <p :if={@c.relation == :different_albums}>
          They are different albums, so one of them is a mistake.
        </p>
        <p :if={@c.differences != []}>
          They differ in:
          <span :for={{label, a, b} <- @c.differences} class="mr-2 whitespace-nowrap">
            <span class="text-muted">{label}</span> {a} vs {b};
          </span>
        </p>
        <p :if={coverage_note(@row.link)} id={"#{@id}-coverage"} class="text-warning">
          {coverage_note(@row.link)}
        </p>
        <p :if={@row.waiting} id={"#{@id}-waiting"} class="text-muted">
          Reading more details from {source_name(@source)}… this box fills in when they arrive.
        </p>
      </section>

      <section id={"#{@id}-which"} class="space-y-1">
        <h4 class="font-semibold">Which fits your files</h4>
        <p>{headline(@row, @c, @source)}</p>
        <p :for={line <- reasons(@c, @source)} class="text-muted">{line}</p>
      </section>

      <section id={"#{@id}-options"} class="space-y-2">
        <h4 class="font-semibold">Your options</h4>
        <p class="text-muted">
          Nothing is written to your files by this choice. Pick one:
        </p>
        <div class="grid gap-2 md:grid-cols-2">
          <div class="space-y-1 rounded-box border border-base-300 p-3">
            <p :if={recommended(@c) == :tags} class="badge badge-primary badge-sm">Suggested</p>
            {render_slot(@use_action)}
            <p class="text-muted">{use_effect(@row, @source)}</p>
          </div>
          <div :if={@c.current} class="space-y-1 rounded-box border border-base-300 p-3">
            <p :if={recommended(@c) == :current} class="badge badge-primary badge-sm">Suggested</p>
            {render_slot(@keep_action)}
            <p class="text-muted">{keep_effect(@row, @source)}</p>
          </div>
        </div>
      </section>

      <h4 class="font-semibold">The evidence</h4>
      <div class="overflow-x-auto">
        <table id={"#{@id}-table"} class="table table-sm">
          <thead>
            <tr>
              <th></th>
              <th>Your files</th>
              <th>
                {pick_label(@row.link)}
                <.link_out source={@source} link={@row.link} />
              </th>
              <th :if={@c.current}>
                Currently linked <.link_out source={@source} link={@c.current.link} />
              </th>
            </tr>
          </thead>
          <tbody>
            <tr :for={r <- @c.rows} data-field={r.label}>
              <th class="font-normal text-muted">{r.label}</th>
              <td>{r.ours || "—"}</td>
              <.value cell={r.tags} />
              <.value :if={@c.current} cell={r.current} />
            </tr>
          </tbody>
        </table>
      </div>

      <details :if={@c.tracklist != []} id={"#{@id}-tracks"} class="rounded-box bg-base-200 p-2">
        <summary class="cursor-pointer">Compare the tracks one by one</summary>
        <div class="mt-2 overflow-x-auto">
          <table class="table table-xs">
            <thead>
              <tr>
                <th>#</th>
                <th>Your files</th>
                <th>{pick_label(@row.link)}</th>
                <th :if={@c.current}>Currently linked</th>
              </tr>
            </thead>
            <tbody>
              <tr :for={t <- @c.tracklist}>
                <td class="text-muted">{place(t.place)}</td>
                <td>{track(t.ours)}</td>
                <td class={differs(t.ours, t.tags)}>{track(t.tags)}</td>
                <td :if={@c.current} class={differs(t.ours, t.current)}>{track(t.current)}</td>
              </tr>
            </tbody>
          </table>
        </div>
      </details>
    </div>
    """
  end

  attr :title, :string, required: true
  attr :source, :string, required: true
  attr :link, :map, required: true

  defp artist_profile(assigns) do
    assigns = assign(assigns, :p, assigns.link.details["profile"] || %{})

    ~H"""
    <div class="space-y-1 rounded-box bg-base-200 p-3">
      <p class="text-xs uppercase text-muted">{@title}</p>
      <p class="font-medium">
        {@link.name || @link.external_id}
        <.link_out source={@source} link={@link} />
      </p>
      <p :if={@p["type"] || @p["country"]} class="text-muted">
        {[@p["type"], @p["country"]] |> Enum.reject(&is_nil/1) |> Enum.join(" · ")}
      </p>
      <p :if={@p["real_name"]}>Real name: {@p["real_name"]}</p>
      <p :if={@p["note"]}>{@p["note"]}</p>
      <p :if={@p["names"]} class="text-muted">Also known as: {Enum.join(@p["names"], ", ")}</p>
      <p :if={@p == %{}} class="text-muted">No more details yet.</p>
    </div>
    """
  end

  # How much of the set the rip logs could vouch for, when it's only part.
  defp coverage_note(%{origin: :disc_id, details: %{"disc_check" => check}}) do
    discs = check["discs"] || 0
    logs = check["logs"] || 0
    known = check["known"] || 0

    gaps =
      [
        discs > logs and
          "Your files have #{discs} discs but only #{logs} had a rip log to check.",
        logs > known and
          "MusicBrainz doesn't know #{logs - known} of the #{logs} logged discs by their disc ID, so those weren't checked."
      ]
      |> Enum.filter(& &1)

    if gaps != [],
      do:
        Enum.join(gaps, " ") <>
          " This answer rests on the discs that could be checked, so it is weaker evidence than it looks."
  end

  defp coverage_note(_link), do: nil

  # Both pages answer with one ID: the source merged them.
  defp merged?(%{link: link, current: current}) when not is_nil(current) do
    id = get_in(link.details, ["profile", "id"])
    id != nil and id == get_in(current.details, ["profile", "id"])
  end

  defp merged?(_row), do: false

  # The names the merged page goes by, so "Foe" and "Hannah Lou Clark" both show.
  defp merged_names(%{link: link, current: current}) do
    ([link.name, current && current.name] ++
       (get_in(link.details, ["profile", "names"]) || []))
    |> Enum.reject(&(&1 in [nil, ""]))
    |> Enum.uniq_by(&key/1)
  end

  # The other artist is known by the name in this one's aliases: the same person.
  defp name_in_other?(row), do: alias_hit(row) != nil

  defp alias_hit(%{link: link, current: current}) when not is_nil(current) do
    find_alias(link, current) || find_alias(current, link)
  end

  defp alias_hit(_row), do: nil

  defp find_alias(a, b) do
    names = get_in(a.details, ["profile", "names"]) || []
    real = get_in(a.details, ["profile", "real_name"])
    other = b.name

    if other && Enum.any?([real | names], &(&1 && key(&1) == key(other))),
      do: {a.name, b.name}
  end

  defp name_in_other_text(row) do
    {x, y} = alias_hit(row)

    "“#{x}” and “#{y}” are listed as names of the same artist, so these two are probably the same person under different names."
  end

  defp artist_wrong(row, source) do
    name = source_name(source)
    named = row.link.name || row.link.external_id
    linked = row.current && (row.current.name || row.current.external_id)

    if linked,
      do:
        "The #{name} artist your tags point to is “#{named}”, but Cantella has “#{row.name}” linked to “#{linked}”. An artist can be linked to only one, so they disagree.",
      else: "The #{name} artist your tags point to is “#{named}”."
  end

  attr :cell, :map, required: true

  defp value(assigns) do
    ~H"""
    <td class={[
      @cell.status == :disagree && "text-warning",
      @cell.status == :agree && "text-success"
    ]}>
      <span :if={@cell.status == :agree} aria-label="matches">✓</span>
      <span :if={@cell.status == :disagree} aria-label="differs">✗</span>
      {@cell.value || "—"}
    </td>
    """
  end

  attr :source, :string, required: true
  attr :link, :map, required: true

  defp link_out(assigns) do
    ~H"""
    <a
      href={source_url(@source, @link)}
      target="_blank"
      rel="noopener"
      class="link text-xs font-normal"
      title={"Open on #{source_name(@source)}"}
    >
      ↗
    </a>
    """
  end

  ## Words

  defp headline(row, c, source) do
    name = source_name(source)

    case c.verdict do
      %{favours: :tags} ->
        "The #{pick_noun(row.link)} fits your files better than the linked one."

      %{favours: :current} ->
        "The linked release fits your files better than the one the #{pick_noun(row.link)}."

      %{kind: :close} ->
        "Both #{name} releases fit your files about equally well."

      _ ->
        "Not enough is known yet to say which #{name} release is right."
    end
  end

  defp whats_wrong(row, c, source) do
    name = source_name(source)
    linked = c.current && describe(c.current.link)
    named = describe(row.link)

    asked =
      if row.link.origin == :disc_id,
        do: "The disc in your rip log matches the #{name} release #{named}",
        else: "The #{name} release ID in your files' tags is #{named}"

    if linked,
      do:
        "#{asked}, but Cantella has this album linked to #{linked}. An album can be linked to only one, so they disagree.",
      else: "#{asked}."
  end

  # A release by its title and what tells editions apart, so two releases with
  # the same title can be told apart: “Contraband” (CD, 2004, US, Label CAT1, 12 tracks).
  defp describe(link) do
    title = "“#{link.name || link.external_id}”"
    facts = link.details["facts"]

    if is_map(facts) do
      tracks = facts["tracks"]

      parts =
        [
          facts["media"],
          facts["date"],
          facts["country"],
          Enum.join(
            Enum.reject([facts["label"], facts["catalog_number"]], &(&1 in [nil, ""])),
            " "
          ),
          facts["barcode"] && "barcode #{facts["barcode"]}",
          is_list(tracks) && tracks != [] &&
            ngettext("1 track", "%{count} tracks", length(tracks))
        ]
        |> Enum.reject(&(&1 in [nil, false, ""]))

      if parts == [], do: title, else: "#{title} (#{Enum.join(parts, ", ")})"
    else
      "#{title} (details not read yet)"
    end
  end

  defp recommended(%{verdict: %{favours: favours}}), do: favours

  defp use_effect(row, source) do
    name = source_name(source)
    from = if row.link.origin == :disc_id, do: "the rip log's", else: "the tags'"

    "Cantella links this album to #{from} #{name} release and turns the other one down, so it isn't suggested again. " <>
      "From then on, Cantella takes its suggestions (year, label, track list…) from this release."
  end

  defp keep_effect(row, source) do
    name = source_name(source)
    from = if row.link.origin == :disc_id, do: "the rip log's", else: "the tags'"

    "Cantella keeps the current link and turns #{from} #{name} release down, so it isn't suggested again. " <>
      "Your files still name the other release, so Cantella will then offer, under Suggested values, " <>
      "to change that ID in your files' tags. Nothing is written unless you approve it."
  end

  # Why, in plain sentences, from what disagrees.
  defp reasons(c, source) do
    name = source_name(source)

    [
      side_reason("The #{pick_noun_of(c)}", c.tags),
      c.current && side_reason("The linked one", c.current),
      c.tags.facts == nil && "No details of the #{pick_noun_of(c)} yet from #{name}."
    ]
    |> Enum.reject(&(&1 in [nil, false, ""]))
  end

  defp side_reason(_who, %{facts: nil}), do: nil

  defp side_reason(who, %{agrees: agrees, disagrees: disagrees}) do
    fields = fn list -> Enum.map_join(list, ", ", &Compare.field_name/1) end

    case {agrees, disagrees} do
      {[], []} -> "#{who} has nothing to compare with your files."
      {a, []} -> "#{who} matches your files on #{fields.(a)}."
      {[], d} -> "#{who} differs from your files on #{fields.(d)}."
      {a, d} -> "#{who} matches your files on #{fields.(a)}, but differs on #{fields.(d)}."
    end
  end

  defp pick_noun_of(c), do: pick_noun(c.tags.link)

  defp pick_noun(%{origin: :disc_id}), do: "rip log's disc"
  defp pick_noun(_link), do: "tags' release"

  defp pick_label(%{origin: :disc_id}), do: "What the rip log's disc is"
  defp pick_label(_link), do: "What the tags name"

  ## Cells

  defp place({disc, number}), do: "#{disc}.#{number}"

  defp track(nil), do: "—"
  defp track({title, nil}), do: title || "—"
  defp track({title, ms}), do: "#{title || "—"} (#{Format.duration(ms)})"

  defp differs({a, _}, {b, _}) when is_binary(a) and is_binary(b) do
    if key(a) == key(b), do: nil, else: "text-warning"
  end

  defp differs(nil, _theirs), do: nil
  defp differs(_ours, nil), do: "text-warning"
  defp differs(_ours, _theirs), do: nil

  defp key(text), do: text |> String.downcase() |> String.replace(~r/[^\p{L}\p{N}]/u, "")

  defp source_name("discogs"), do: "Discogs"
  defp source_name("musicbrainz"), do: "MusicBrainz"

  defp source_url("discogs", link), do: Cantella.Discogs.url(link)
  defp source_url("musicbrainz", link), do: Cantella.MusicBrainz.url(link)
end
