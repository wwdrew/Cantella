defmodule CantellaWeb.DiscoverLive do
  @moduledoc """
  Discover (#156): music you don't have, from your own library. New lists
  albums that newly appeared in your artists' Discographies, each to Want,
  mark Not interested, or mark Seen.
  """
  use CantellaWeb, :live_view

  alias Cantella.{Authorization, Discover}
  alias Cantella.Acquisition.Wanting
  alias Cantella.Discogs.Checklist

  on_mount {CantellaWeb.UserAuth, {:require, :view_library}}

  # Refreshes can change the lists many times a second; reload at most this often.
  @reload_ms 1_000

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Discover.subscribe()
      Cantella.Discogs.subscribe()
      Cantella.MusicBrainz.subscribe()
      Cantella.Acquisition.subscribe()
    end

    {:ok,
     assign(socket,
       page_title: "Discover",
       can_edit: Authorization.can?(socket.assigns.current_scope, :edit_library),
       tab: :new,
       reload?: false
     )}
  end

  @impl true
  def handle_params(_params, _uri, socket), do: {:noreply, load(socket)}

  defp load(socket) do
    {:ok, new} = Discover.new(socket.assigns.current_scope)
    assign(socket, new: new, new_count: Enum.sum_by(new, &length(&1.entries)))
  end

  @impl true
  def handle_info(:reload, socket), do: {:noreply, socket |> assign(:reload?, false) |> load()}

  def handle_info({_source, :changed}, %{assigns: %{reload?: true}} = socket),
    do: {:noreply, socket}

  def handle_info({_source, :changed}, socket) do
    Process.send_after(self(), :reload, @reload_ms)
    {:noreply, assign(socket, :reload?, true)}
  end

  def handle_info(_other, socket), do: {:noreply, socket}

  @impl true
  def handle_event("want", %{"artist" => artist_id, "key" => key}, socket) do
    entry = find(socket, artist_id, key)
    item = entry.item

    {:ok, wanted} =
      Wanting.want(socket.assigns.current_scope, %{
        artist_id: artist_id,
        source: if(item.item_type == "release-group", do: "musicbrainz", else: "discogs"),
        item_type: item.item_type,
        item_id: item.discogs_id,
        title: item.title,
        year: item.year
      })

    {:noreply, socket |> put_flash(:info, "Wanted: searching for #{wanted.title}.") |> load()}
  end

  def handle_event("not-interested", %{"artist" => artist_id, "key" => key}, socket) do
    entry = find(socket, artist_id, key)

    :ok =
      Checklist.not_interested(
        socket.assigns.current_scope,
        {entry.item.item_type, entry.item.discogs_id},
        true
      )

    {:noreply, load(socket)}
  end

  def handle_event("seen", %{"artist" => artist_id, "key" => key}, socket) do
    :ok = Discover.see(socket.assigns.current_scope, find(socket, artist_id, key).keys)
    {:noreply, load(socket)}
  end

  def handle_event("see-all", _params, socket) do
    :ok = Discover.see_all(socket.assigns.current_scope)
    {:noreply, socket |> put_flash(:info, "Marked everything in New as seen.") |> load()}
  end

  defp find(socket, artist_id, key) do
    socket.assigns.new
    |> Enum.find(&(&1.artist.id == artist_id))
    |> Map.fetch!(:entries)
    |> Enum.find(&(key(&1) == key))
  end

  defp key(entry), do: "#{entry.item.item_type}-#{entry.item.discogs_id}"

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket}>
      <.header>
        Discover
        <:subtitle>Music you don't have yet, found from the music you do.</:subtitle>
        <:actions>
          <button
            :if={@can_edit and @tab == :new and @new != []}
            id="see-all"
            phx-click="see-all"
            data-confirm="Mark everything in New as seen?"
            class="btn btn-sm"
          >
            Mark all seen
          </button>
        </:actions>
      </.header>

      <div role="tablist" class="tabs tabs-border mb-4">
        <.link
          id="tab-new"
          role="tab"
          patch={~p"/discover"}
          class={["tab gap-2", @tab == :new && "tab-active"]}
        >
          New <span :if={@new_count > 0} class="badge badge-sm badge-primary">{@new_count}</span>
        </.link>
      </div>

      <p :if={@new == []} id="new-empty" class="text-sm text-base-content/60">
        Nothing new. When a refresh finds an album your artists' Discogs or MusicBrainz lists
        didn't have before, it's listed here.
      </p>

      <div :if={@new != []} id="new" class="space-y-4">
        <section
          :for={%{artist: artist, entries: entries} <- @new}
          id={"new-artist-#{artist.id}"}
          class="rounded-box border border-base-300"
        >
          <h2 class="border-b border-base-300 px-4 py-2 font-medium">
            <.link navigate={~p"/artists/#{artist.id}"} class="hover:underline">
              {artist.name}
            </.link>
          </h2>
          <ul class="divide-y divide-base-300">
            <li
              :for={entry <- entries}
              id={"new-#{key(entry)}"}
              class="flex flex-wrap items-center gap-3 px-4 py-2"
            >
              <img
                :if={entry.item.thumb}
                src={entry.item.thumb}
                alt=""
                class="size-10 rounded object-cover"
              />
              <div
                :if={!entry.item.thumb}
                class="grid size-10 place-items-center rounded bg-base-200"
              >
                <.icon name="hero-musical-note" class="size-5 text-base-content/40" />
              </div>
              <div class="min-w-0 flex-1">
                <p class="font-medium">{entry.item.title}</p>
                <p class="text-xs text-base-content/60">
                  {[kind_name(entry.item.kind), entry.item.year]
                  |> Enum.filter(& &1)
                  |> Enum.join(" · ")} · appeared {CantellaWeb.Format.datetime(entry.appeared_at)}
                </p>
              </div>
              <div :if={@can_edit} class="flex gap-1">
                <button
                  phx-click="want"
                  phx-value-artist={artist.id}
                  phx-value-key={key(entry)}
                  class="btn btn-xs btn-primary"
                >
                  Want
                </button>
                <button
                  phx-click="not-interested"
                  phx-value-artist={artist.id}
                  phx-value-key={key(entry)}
                  class="btn btn-xs btn-ghost"
                >
                  Not interested
                </button>
                <button
                  phx-click="seen"
                  phx-value-artist={artist.id}
                  phx-value-key={key(entry)}
                  class="btn btn-xs btn-ghost"
                >
                  Seen
                </button>
              </div>
            </li>
          </ul>
        </section>
      </div>
    </Layouts.app>
    """
  end

  defp kind_name(:album), do: "Album"
  defp kind_name(:ep), do: "EP"
  defp kind_name(:single), do: "Single"
  defp kind_name(:live), do: "Live"
  defp kind_name(:compilation), do: "Compilation"
  defp kind_name(:other), do: "Other"
  defp kind_name(nil), do: nil
end
