defmodule SongOrbitWeb.Catalogue.ReleaseLive do
  use SongOrbitWeb, :live_view

  import SongOrbitWeb.CatalogueComponents

  alias SongOrbit.Catalogue
  alias SongOrbitWeb.Format

  on_mount {SongOrbitWeb.UserAuth, {:require, :view_library}}

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    case Catalogue.get_release(socket.assigns.current_scope, id) do
      {:ok, release} ->
        {:ok,
         socket
         |> assign(:page_title, release.title)
         |> assign(:release, release)
         |> assign(:discs, Enum.group_by(release.tracks, & &1.disc_number) |> Enum.sort())}

      {:error, _} ->
        {:ok,
         socket
         |> put_flash(:error, "That Release isn't in the catalogue.")
         |> push_navigate(to: ~p"/releases")}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket}>
      <div class="flex flex-col gap-6 sm:flex-row sm:items-end">
        <.cover
          hash={@release.artwork_hash}
          alt={@release.title}
          file_types={@release.file_types}
          class="w-48 shrink-0 shadow-lg sm:w-56"
        />
        <div class="min-w-0 space-y-1">
          <p class="text-xs font-medium uppercase tracking-wider text-base-content/60">
            {if @release.compilation, do: "Compilation", else: "Release"}
          </p>
          <h1 class="text-2xl font-semibold leading-tight sm:text-3xl">{@release.title}</h1>
          <p class="text-base-content/80">
            <.link
              :if={@release.artist}
              navigate={~p"/artists/#{@release.artist.id}"}
              id="release-artist"
              class="font-medium hover:underline"
            >
              {@release.artist.name}
            </.link>
            <span :if={!@release.artist}>Unknown artist</span>
            <span :if={@release.date} class="text-base-content/60">· {@release.date}</span>
          </p>
          <p class="text-sm text-base-content/60">
            {ngettext("1 track", "%{count} tracks", length(@release.tracks))}
            <span :if={length(@discs) > 1}>· {length(@discs)} discs</span>
            · {Format.duration(total_length(@release.tracks))}
          </p>
        </div>
      </div>

      <section :for={{disc, tracks} <- @discs} id={"disc-#{disc}"} class="space-y-1">
        <h2 :if={length(@discs) > 1} class="pt-2 text-sm font-semibold text-base-content/70">
          Disc {disc}
        </h2>
        <ol class="divide-y divide-base-300 rounded-box border border-base-300">
          <li
            :for={track <- tracks}
            id={"track-#{track.id}"}
            class="flex items-center gap-3 px-3 py-2 text-sm sm:px-4"
          >
            <span class="w-6 shrink-0 text-right tabular-nums text-base-content/50">
              {track.track_number}
            </span>
            <div class="min-w-0 flex-1">
              <p class="truncate">{track.title}</p>
              <p
                :if={track.artist && track.artist_id != @release.artist_id}
                class="truncate text-xs text-base-content/60"
              >
                <.link navigate={~p"/artists/#{track.artist.id}"} class="hover:underline">
                  {track.artist.name}
                </.link>
              </p>
            </div>
            <span
              :if={length(present(track.audio_files)) > 1}
              class="badge badge-warning badge-sm"
              title="More than one file holds this track"
            >
              Duplicate
            </span>
            <span class="flex shrink-0 gap-1">
              <.link
                :for={file <- track.audio_files}
                navigate={~p"/library/files/#{file.id}"}
                class={["badge badge-sm badge-ghost", file.missing_since && "line-through opacity-60"]}
                title={file.relative_path}
              >
                {Format.format(file.format)}
              </.link>
            </span>
            <span class="w-12 shrink-0 text-right tabular-nums text-base-content/60">
              {Format.duration(track.recording.length_ms)}
            </span>
          </li>
        </ol>
      </section>
    </Layouts.app>
    """
  end

  defp present(files), do: Enum.reject(files, & &1.missing_since)

  defp total_length(tracks) do
    tracks |> Enum.map(&(&1.recording.length_ms || 0)) |> Enum.sum()
  end
end
