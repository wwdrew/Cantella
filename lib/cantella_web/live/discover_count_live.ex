defmodule CantellaWeb.DiscoverCountLive do
  @moduledoc """
  How many albums are new in Discover (#156), beside its menu item.
  Rendered sticky from the sidebar, so it's counted once, not per page,
  and again whenever the lists, Wanted, or what's Seen change.
  """
  use CantellaWeb, :live_view

  alias Cantella.Discover

  on_mount {CantellaWeb.UserAuth, :require_authenticated}

  # Refreshes can change the lists many times a second; count at most this often.
  @recount_ms 5_000

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Discover.subscribe()
      Cantella.Discogs.subscribe()
      Cantella.MusicBrainz.subscribe()
      Cantella.Acquisition.subscribe()
    end

    # Counted once connected, apart from the page: this is its own process.
    if connected?(socket), do: send(self(), :recount)
    # The last answer shows at once.
    found =
      case Cantella.Recent.get(key(socket)) do
        {:ok, found} -> found
        :none -> []
      end

    {:ok, assign(socket, count: total(found), recount?: false)}
  end

  # Shared with every other tab, and with Discover and Overview.
  defp count(socket) do
    scope = socket.assigns.current_scope

    found =
      Cantella.Recent.run(key(socket), fn ->
        {:ok, found} = Discover.new(scope)
        found
      end)

    assign(socket, :count, total(found))
  end

  defp key(socket), do: {:discover_new, socket.assigns.current_scope.user.id}

  defp total(found), do: Enum.sum_by(found, &length(&1.entries))

  @impl true
  def handle_info(:recount, socket),
    do: {:noreply, socket |> assign(:recount?, false) |> count()}

  # Seeing or wanting something is the User's own doing: show it at once.
  def handle_info({source, :changed}, socket) when source in [:discover, :acquisition],
    do: {:noreply, count(socket)}

  def handle_info({_source, :changed}, %{assigns: %{recount?: true}} = socket),
    do: {:noreply, socket}

  def handle_info({_source, :changed}, socket) do
    Process.send_after(self(), :recount, @recount_ms)
    {:noreply, assign(socket, :recount?, true)}
  end

  def handle_info(_other, socket), do: {:noreply, socket}

  @impl true
  def render(assigns) do
    ~H"""
    <span :if={@count > 0} id="discover-count" class="badge badge-sm badge-primary">
      {@count}
    </span>
    """
  end
end
