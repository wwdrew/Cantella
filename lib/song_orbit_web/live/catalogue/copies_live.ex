defmodule SongOrbitWeb.Catalogue.CopiesLive do
  @moduledoc """
  Copies SongOrbit made, and whether they're up with their originals
  (#37): out of date by tags or cover (Update Copies), or by audio
  (Convert again); made with older settings (Convert again, if wanted);
  or with an original that's gone. Nothing changes by itself.
  """
  use SongOrbitWeb, :live_view

  alias SongOrbit.Authorization
  alias SongOrbit.Conversion.Upkeep

  on_mount {SongOrbitWeb.UserAuth, {:require, :view_library}}

  @sections [
    {:tags, "Tags or cover changed",
     "Their originals' tags or cover changed since. Updating writes the changes to the Copies as a Tag Change, without encoding again."},
    {:audio, "Audio changed",
     "Their originals' audio changed since, such as a better rip. Converting again replaces each Copy in place."},
    {:settings, "Made with older settings",
     "The quality settings for their format changed since. Nothing's wrong; convert them again if you want."},
    {:original_gone, "Original gone",
     "Their originals are missing or deleted. The Copies are left exactly as they are."}
  ]

  @impl true
  def mount(_params, _session, socket) do
    {:ok, socket |> assign(:page_title, "Copies") |> load()}
  end

  defp load(socket) do
    by_state = Upkeep.copies() |> Enum.group_by(& &1.state)

    assign(socket,
      by_state: by_state,
      current: length(Map.get(by_state, :current, [])),
      replaygain: SongOrbit.ReplayGain.copies_needing()
    )
  end

  @impl true
  def handle_event("update", params, socket) do
    ids = ids(params, socket, :tags)
    :ok = Upkeep.update(socket.assigns.current_scope, ids)

    {:noreply,
     socket
     |> put_flash(:info, "Bringing #{plural(ids)} up to date; see Tag History.")
     |> load()}
  end

  def handle_event("replaygain", params, socket) do
    ids =
      case params do
        %{"release" => id} -> [id]
        _ -> socket.assigns.replaygain |> Enum.map(& &1.release_id) |> Enum.uniq()
      end

    :ok = SongOrbit.ReplayGain.write(socket.assigns.current_scope, ids, only: :copies)

    {:noreply,
     socket
     |> put_flash(:info, "Writing ReplayGain to the Copies; see Tag History.")
     |> load()}
  end

  def handle_event("convert-again", %{"state" => state} = params, socket) do
    ids = ids(params, socket, String.to_existing_atom(state))

    case Upkeep.convert_again(socket.assigns.current_scope, ids) do
      {:ok, batch_id} ->
        {:noreply, push_navigate(socket, to: ~p"/conversions/#{batch_id}")}

      _ ->
        {:noreply, put_flash(socket, :error, "There's nothing to convert again.")}
    end
  end

  # One Copy's record, or every one in the section.
  defp ids(%{"id" => id}, _socket, _state), do: [id]

  defp ids(_params, socket, state),
    do: socket.assigns.by_state |> Map.get(state, []) |> Enum.map(& &1.record.id)

  defp plural([_]), do: "1 Copy"
  defp plural(ids), do: "#{length(ids)} Copies"

  @impl true
  def render(assigns) do
    assigns =
      assign(assigns,
        sections: @sections,
        can_edit: Authorization.can?(assigns.current_scope, :edit_library)
      )

    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket}>
      <.header>
        Copies
        <:subtitle>
          Copies SongOrbit converted, and whether they're up with their originals. {@current} up to date.
        </:subtitle>
      </.header>

      <p
        :if={
          @replaygain == [] and
            Enum.all?(@sections, fn {s, _, _} -> Map.get(@by_state, s, []) == [] end)
        }
        id="copies-fine"
        class="text-sm text-base-content/60"
      >
        Every Copy is up to date.
      </p>

      <section :if={@replaygain != []} id="copies-replaygain" class="mt-6 space-y-2">
        <div class="flex flex-wrap items-center gap-2">
          <h2 class="font-semibold">ReplayGain missing or out of date</h2>
          <span class="tabular-nums text-sm text-base-content/60">{length(@replaygain)}</span>
          <button
            :if={@can_edit}
            id="copies-replaygain-all"
            phx-click="replaygain"
            class="btn btn-xs btn-primary ml-auto"
          >
            Write ReplayGain
          </button>
        </div>
        <p class="text-sm text-base-content/60">
          Copies made before ReplayGain was measured, or whose own ReplayGain differs from what was
          measured on them. Writing is a Tag Change you can undo.
        </p>
        <ul class="divide-y divide-base-300 text-sm">
          <li
            :for={set <- @replaygain}
            id={"copies-replaygain-#{set.id}"}
            class="flex flex-wrap items-baseline gap-2 py-2"
          >
            <.link navigate={~p"/releases/#{set.release_id}"} class="hover:underline">
              {set.release.title}
            </.link>
            <span class="text-xs text-base-content/60">in {set.storage_root.name}</span>
            <span class="text-xs">
              {SongOrbitWeb.ReplayGainComponents.status_text(set.status)}
            </span>
            <button
              :if={@can_edit}
              phx-click="replaygain"
              phx-value-release={set.release_id}
              class="link ml-auto text-xs"
            >
              Write
            </button>
          </li>
        </ul>
      </section>

      <section
        :for={{state, title, explanation} <- @sections}
        :if={Map.get(@by_state, state, []) != []}
        id={"copies-#{state}"}
        class="mt-6 space-y-2"
      >
        <div class="flex flex-wrap items-center gap-2">
          <h2 class="font-semibold">{title}</h2>
          <span class="tabular-nums text-sm text-base-content/60">{length(@by_state[state])}</span>
          <button
            :if={@can_edit and state == :tags}
            id="copies-update-all"
            phx-click="update"
            class="btn btn-xs btn-primary ml-auto"
          >
            Update Copies
          </button>
          <button
            :if={@can_edit and state in [:audio, :settings]}
            id={"copies-convert-all-#{state}"}
            phx-click="convert-again"
            phx-value-state={state}
            class="btn btn-xs ml-auto"
          >
            Convert again
          </button>
        </div>
        <p class="text-sm text-base-content/60">{explanation}</p>
        <ul class="divide-y divide-base-300 text-sm">
          <li
            :for={item <- @by_state[state]}
            id={"copy-#{item.copy.id}"}
            class="flex flex-wrap items-baseline gap-2 py-2"
          >
            <.link
              navigate={~p"/library/files/#{item.copy.id}"}
              class="font-mono text-xs hover:underline"
            >
              {item.copy.storage_root.name}: {item.copy.relative_path}
            </.link>
            <span :if={item.original} class="text-xs text-base-content/60">
              from
              <.link navigate={~p"/library/files/#{item.original.id}"} class="hover:underline">
                {item.original.relative_path}
              </.link>
            </span>
            <button
              :if={@can_edit and state == :tags}
              phx-click="update"
              phx-value-id={item.record.id}
              class="link ml-auto text-xs"
            >
              Update
            </button>
            <button
              :if={@can_edit and state in [:audio, :settings]}
              phx-click="convert-again"
              phx-value-id={item.record.id}
              phx-value-state={state}
              class="link ml-auto text-xs"
            >
              Convert again
            </button>
          </li>
        </ul>
      </section>
    </Layouts.app>
    """
  end
end
