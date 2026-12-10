defmodule CantellaWeb.WorklistComponents do
  @moduledoc """
  What every Metadata worklist page shares, so they all look and work the
  same way: a plain "What is this page?" box, then the work grouped by
  Artist (folded to start with), each Artist's items folding open and shut
  too, each header carrying a summary.

  A page calls `init/1` once in `mount/3`, which keeps which groups are
  open, and builds its groups with `by_artist/2`.
  """
  use CantellaWeb, :html

  import Phoenix.LiveView, only: [attach_hook: 4]

  ## Which groups are open

  @doc """
  Gives the page an `open` set of Artist keys and a `folded` set of item
  keys, and handles the clicks that change them.
  """
  def init(socket) do
    socket
    |> Phoenix.Component.assign(open: MapSet.new(), folded: MapSet.new())
    |> attach_hook(:worklist, :handle_event, fn
      "toggle-artist", %{"key" => key}, socket ->
        {:halt, Phoenix.Component.update(socket, :open, &toggle(&1, key))}

      "toggle-item", %{"key" => key}, socket ->
        {:halt, Phoenix.Component.update(socket, :folded, &toggle(&1, key))}

      _event, _params, socket ->
        {:cont, socket}
    end)
  end

  defp toggle(set, key),
    do: if(MapSet.member?(set, key), do: MapSet.delete(set, key), else: MapSet.put(set, key))

  ## Grouping

  @doc """
  `rows` grouped by Artist, in the order of their names: `%{key, name,
  rows}`. `release` says how to get a row's Release (with its Artist loaded).
  """
  def by_artist(rows, release \\ & &1.release) do
    rows
    |> Enum.group_by(fn row ->
      case release.(row) do
        %{artist_id: nil} -> "none"
        %{artist_id: id} -> to_string(id)
      end
    end)
    |> Enum.map(fn {key, [first | _] = rows} ->
      artist = release.(first).artist
      %{key: key, name: (artist && artist.name) || "Unknown artist", rows: rows}
    end)
    |> Enum.sort_by(&String.downcase(&1.name))
  end

  ## What the page is

  attr :id, :string, required: true
  attr :title, :string, default: "What is this page?"
  attr :steps, :list, default: [], doc: "what to do, one plain sentence per step"
  attr :note, :string, default: "Nothing changes until you press a button."
  slot :inner_block, required: true, doc: "what this is, and why it matters"

  @doc "A short plain-language box saying what the page is for and what to do."
  def help_panel(assigns) do
    ~H"""
    <section id={@id} class="panel mb-4 space-y-2 text-sm">
      <h2 class="font-semibold">{@title}</h2>
      <p>{render_slot(@inner_block)}</p>
      <ol :if={@steps != []} class="list-decimal space-y-1 pl-5">
        <li :for={step <- @steps}>{step}</li>
      </ol>
      <p :if={@note} class="text-muted">{@note}</p>
    </section>
    """
  end

  ## Folding

  attr :id, :string, required: true, doc: "the group's element ID; `-toggle` is its button"
  attr :group, :map, required: true, doc: "`%{key, name, rows}`"
  attr :open, :any, required: true, doc: "the page's `open` set"
  attr :keep, :boolean, default: false, doc: "keep a folded group's contents (hidden) in the page"
  slot :summary, doc: "text after the name: what's inside"
  slot :inner_block, required: true

  @doc "An Artist's work, folded until opened, with its summary in the header."
  def artist_fold(assigns) do
    assigns = assign(assigns, :open?, MapSet.member?(assigns.open, assigns.group.key))

    ~H"""
    <section id={@id} class="panel p-0">
      <button
        id={"#{@id}-toggle"}
        type="button"
        phx-click="toggle-artist"
        phx-value-key={@group.key}
        aria-expanded={to_string(@open?)}
        class="flex w-full flex-wrap items-center gap-x-3 px-4 py-3 text-left"
      >
        <.icon
          name={if @open?, do: "hero-chevron-down", else: "hero-chevron-right"}
          class="size-4 shrink-0"
        />
        <span class="font-semibold">{@group.name}</span>
        <span class="text-sm text-muted">{render_slot(@summary, @group)}</span>
      </button>
      <div
        :if={@open? or @keep}
        class={["space-y-2 border-t border-base-200 p-3", !@open? && "hidden"]}
      >
        {render_slot(@inner_block, @group)}
      </div>
    </section>
    """
  end

  attr :id, :string, required: true, doc: "`-toggle` is its button"
  attr :key, :string, required: true
  attr :folded, :any, required: true, doc: "the page's `folded` set"
  attr :keep, :boolean, default: false, doc: "keep a folded item's contents (hidden) in the page"
  slot :header, required: true, doc: "the title and summary"
  slot :inner_block, required: true

  @doc "One item (a Release, usually) inside an Artist, open to start with."
  def item_fold(assigns) do
    assigns = assign(assigns, :open?, !MapSet.member?(assigns.folded, assigns.key))

    ~H"""
    <div id={@id} class="rounded-box border border-base-200">
      <button
        id={"#{@id}-toggle"}
        type="button"
        phx-click="toggle-item"
        phx-value-key={@key}
        aria-expanded={to_string(@open?)}
        class="flex w-full flex-wrap items-center gap-x-3 px-3 py-2 text-left"
      >
        <.icon
          name={if @open?, do: "hero-chevron-down", else: "hero-chevron-right"}
          class="size-4 shrink-0"
        />
        {render_slot(@header)}
      </button>
      <div :if={@open? or @keep} class={["border-t border-base-200 p-3", !@open? && "hidden"]}>
        {render_slot(@inner_block)}
      </div>
    </div>
    """
  end

  @doc "The share of a group's rows for which `fun` is true, as a count."
  def count(group, fun), do: Enum.count(group.rows, fun)
end
