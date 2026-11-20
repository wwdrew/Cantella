defmodule CantellaWeb.LibraryCountLive do
  @moduledoc """
  Live Artists or Albums count in the sidebar (#169): ticks up as a Scan
  catalogues the library, with a pulse while the library is being built.
  Sticky, so every page shares one counter per kind.
  """
  use CantellaWeb, :live_view

  import Ecto.Query

  alias Cantella.{Activity, Catalogue, Library, Repo}
  alias Cantella.Catalogue.Release

  on_mount {CantellaWeb.UserAuth, :require_authenticated}

  # Scans and cataloguing fire often; don't thrash the DB.
  @recount_ms 750

  @building_workers ~w(
    Cantella.Library.ScanWorker
    Cantella.Library.InspectWorker
    Cantella.Catalogue.CatalogueWorker
  )

  @impl true
  def mount(_params, session, socket) do
    kind = kind!(session["kind"])

    if connected?(socket) do
      Library.subscribe_scans()
      Catalogue.Grouping.subscribe()
      Activity.subscribe()
      send(self(), :recount)
    end

    {:ok,
     assign(socket,
       kind: kind,
       count: 0,
       building?: false,
       phase: nil,
       recount?: false
     )}
  end

  defp kind!("artists"), do: :artists
  defp kind!("albums"), do: :albums

  @impl true
  def handle_info(:recount, socket) do
    {:noreply, socket |> assign(:recount?, false) |> recount()}
  end

  def handle_info({:scan, _scan}, socket), do: schedule_recount(socket)
  def handle_info({:release_groups, :changed}, socket), do: {:noreply, recount(socket)}
  def handle_info(:activity_changed, socket), do: schedule_recount(socket)
  def handle_info({:progress, _id, _progress}, socket), do: schedule_recount(socket)
  def handle_info(_other, socket), do: {:noreply, socket}

  defp schedule_recount(%{assigns: %{recount?: true}} = socket), do: {:noreply, socket}

  defp schedule_recount(socket) do
    Process.send_after(self(), :recount, @recount_ms)
    {:noreply, assign(socket, :recount?, true)}
  end

  defp recount(socket) do
    {building?, phase} = building()

    assign(socket,
      count: count(socket.assigns.kind),
      building?: building?,
      phase: phase
    )
  end

  defp count(:artists), do: Repo.aggregate(Catalogue.listed_artists(), :count)
  defp count(:albums), do: Repo.aggregate(Release, :count)

  defp building do
    jobs =
      Repo.all(
        from j in Oban.Job,
          where: j.state in ^~w(available scheduled executing retryable),
          where: j.worker in ^@building_workers,
          select: {j.worker, j.state},
          limit: 8
      )

    cond do
      Enum.any?(jobs, fn {w, _} -> w == "Cantella.Library.ScanWorker" end) ->
        {true, :scanning}

      Enum.any?(jobs, fn {w, _} -> w == "Cantella.Library.InspectWorker" end) ->
        {true, :reading}

      Enum.any?(jobs, fn {w, _} -> w == "Cantella.Catalogue.CatalogueWorker" end) ->
        {true, :cataloguing}

      true ->
        {false, nil}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <span
      :if={@count > 0 or @building?}
      id={"nav-count-#{@kind}"}
      phx-hook=".NavCount"
      data-kind={@kind}
      data-value={@count}
      data-building={to_string(@building?)}
      class={[
        "nav-count relative ml-auto inline-flex items-center gap-1.5 text-xs tabular-nums lg:collapsed:hidden",
        @building? && "text-primary",
        !@building? && "text-muted"
      ]}
      title={phase_title(@phase)}
    >
      <span
        :if={@building?}
        class="nav-count-orb relative grid size-3.5 place-items-center"
        aria-hidden="true"
      >
        <span class="absolute inset-0 rounded-full bg-primary/30 animate-ping" />
        <span class="absolute inset-[3px] rounded-full bg-primary/90" />
        <span class="absolute inset-0 rounded-full border-2 border-primary/50 border-t-transparent animate-spin" />
      </span>
      <span class="nav-count-value font-semibold tracking-tight">
        {compact(@count)}
      </span>
    </span>

    <script :type={Phoenix.LiveView.ColocatedHook} name=".NavCount">
      export default {
        mounted() {
          this.from = Number(this.el.dataset.value || 0)
          this.syncBuilding()
        },
        updated() {
          this.syncBuilding()
          const next = Number(this.el.dataset.value || 0)
          if (next !== this.from) this.tick(next)
        },
        destroyed() {
          this.el.closest("a")?.classList.remove("nav-building")
        },
        syncBuilding() {
          this.el.closest("a")?.classList.toggle(
            "nav-building",
            this.el.dataset.building === "true"
          )
        },
        tick(to) {
          const from = this.from
          this.from = to
          const label = this.el.querySelector(".nav-count-value")
          if (!label) return
          if (window.matchMedia("(prefers-reduced-motion: reduce)").matches || from === to) {
            label.textContent = this.compact(to)
            this.flash(label)
            return
          }
          const start = performance.now()
          const duration = Math.min(900, 280 + Math.abs(to - from) * 14)
          const step = (now) => {
            const t = Math.min(1, (now - start) / duration)
            const eased = 1 - Math.pow(1 - t, 3)
            label.textContent = this.compact(Math.round(from + (to - from) * eased))
            if (t < 1) requestAnimationFrame(step)
            else this.flash(label)
          }
          requestAnimationFrame(step)
        },
        flash(label) {
          label.classList.remove("nav-count-pop")
          void label.offsetWidth
          label.classList.add("nav-count-pop")
        },
        compact(n) {
          if (n >= 10000) return Math.floor(n / 1000) + "K"
          if (n >= 1000) return (n / 1000).toFixed(1).replace(/\.0$/, "") + "K"
          return String(n)
        }
      }
    </script>
    """
  end

  defp phase_title(:scanning), do: "Scanning your library"
  defp phase_title(:reading), do: "Reading files"
  defp phase_title(:cataloguing), do: "Updating the catalogue"
  defp phase_title(_), do: nil

  defp compact(n) when n >= 10_000, do: "#{div(n, 1000)}K"

  defp compact(n) when n >= 1000,
    do: "#{:erlang.float_to_binary(n / 1000, decimals: 1) |> String.trim_trailing(".0")}K"

  defp compact(n), do: "#{n}"
end
