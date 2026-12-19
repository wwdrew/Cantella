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
  slot :actions, doc: "the buttons that settle it"

  def conflict_detail(%{row: %{compare: nil}} = assigns), do: ~H""

  def conflict_detail(assigns) do
    assigns = assign(assigns, :c, assigns.row.compare)

    ~H"""
    <div class="space-y-3 text-sm">
      <p class="font-medium">{headline(@row, @c, @source)}</p>
      <p :if={@row.waiting} id={"#{@id}-waiting"} class="text-muted">
        Reading the details from {source_name(@source)}…
      </p>
      <p :for={line <- reasons(@c, @source)} class="text-muted">{line}</p>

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

      <div class="flex flex-wrap gap-2">{render_slot(@actions)}</div>
    </div>
    """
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
