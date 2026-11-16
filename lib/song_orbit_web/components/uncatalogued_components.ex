defmodule SongOrbitWeb.UncataloguedComponents do
  @moduledoc "Marking a Release as an Uncatalogued Release (#48), on its page."
  use SongOrbitWeb, :html

  alias SongOrbit.Catalogue.Uncatalogued

  attr :release, :map, required: true
  attr :hint, :any, default: nil, doc: "`{kind, why}` from Uncatalogued.hint/1"
  attr :can_edit, :boolean, default: false
  attr :editing, :boolean, default: false

  def uncatalogued(assigns) do
    ~H"""
    <div id="uncatalogued" class="space-y-2 text-sm">
      <div
        :if={@release.uncatalogued_kind && !@editing}
        id="uncatalogued-status"
        class="flex flex-wrap items-center gap-2"
      >
        <span class="badge badge-info badge-soft" data-kind={@release.uncatalogued_kind}>
          {Uncatalogued.label(@release.uncatalogued_kind)}
        </span>
        <span class="text-base-content/70">
          Uncatalogued: no catalogue will list it, so SongOrbit doesn't look for its edition.
        </span>
        <span :if={@release.uncatalogued_note} id="uncatalogued-note" class="text-base-content/70">
          · {@release.uncatalogued_note}
        </span>
        <button
          :if={@can_edit}
          id="uncatalogued-edit"
          phx-click="uncatalogued-edit"
          class="btn btn-xs btn-ghost"
        >
          Change…
        </button>
        <button
          :if={@can_edit}
          id="uncatalogued-unmark"
          phx-click="uncatalogued-unmark"
          data-confirm="Make it an ordinary Release again? SongOrbit will look for its edition."
          class="btn btn-xs btn-ghost"
        >
          Not uncatalogued
        </button>
      </div>

      <p
        :if={(@can_edit and @hint) && !@release.uncatalogued_kind && !@editing}
        id="uncatalogued-hint"
        class="flex flex-wrap items-center gap-2 text-base-content/70"
      >
        <.icon name="hero-light-bulb" class="size-4" />
        <%= if elem(@hint, 0) do %>
          This looks like {Uncatalogued.label(elem(@hint, 0)) |> String.downcase()} ({elem(@hint, 1)}).
        <% else %>
          Neither Discogs nor MusicBrainz has this. If it's your own recording, a remaster or a bootleg:
        <% end %>
        <button phx-click="uncatalogued-edit" phx-value-kind={elem(@hint, 0)} class="link">
          Mark it as uncatalogued…
        </button>
        <button id="uncatalogued-dismiss" phx-click="uncatalogued-dismiss" class="link">
          It isn't
        </button>
      </p>

      <form
        :if={@can_edit and @editing}
        id="uncatalogued-form"
        phx-submit="uncatalogued-mark"
        class="flex flex-wrap items-end gap-2 rounded-box border border-base-300 p-3"
      >
        <label class="space-y-1">
          <span class="block text-xs text-base-content/70">What is it?</span>
          <select name="kind" class="select select-sm">
            <option
              :for={{kind, label} <- Uncatalogued.kinds()}
              value={kind}
              selected={kind == (@release.uncatalogued_kind || (@hint && elem(@hint, 0)))}
            >
              {label}
            </option>
          </select>
        </label>
        <label class="min-w-48 flex-1 space-y-1">
          <span class="block text-xs text-base-content/70">Where it came from (optional)</span>
          <input
            type="text"
            name="note"
            value={@release.uncatalogued_note}
            placeholder="e.g. Custom remaster by…, my own recording, 2019"
            class="input input-sm w-full"
          />
        </label>
        <button class="btn btn-sm btn-primary">Mark as uncatalogued</button>
        <button type="button" phx-click="uncatalogued-cancel" class="btn btn-sm btn-ghost">
          Cancel
        </button>
        <p class="w-full text-xs text-base-content/60">
          Kept in SongOrbit only; nothing is written to your files. Its edition links and searches go.
        </p>
      </form>
    </div>
    """
  end
end
