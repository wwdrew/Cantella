defmodule SongOrbitWeb.TaggingComponents do
  @moduledoc """
  Unwritten Tag Changes and their actions, shared by the release and file
  pages. The pages handle `"write-unwritten"` and `"discard-unwritten"`
  with `%{"ids" => comma-separated TagChangeFile ids}`.
  """
  use SongOrbitWeb, :html

  alias SongOrbit.Tagging

  attr :id, :string, required: true
  attr :unwritten, :list, required: true, doc: "from Tagging.unwritten/1"
  attr :can_edit, :boolean, required: true
  attr :show_file, :boolean, default: true

  def unwritten_changes(assigns) do
    ready = for %{ready?: true, change_file: cf} <- assigns.unwritten, do: cf.id
    all = Enum.map(assigns.unwritten, & &1.change_file.id)
    assigns = assign(assigns, ready_ids: Enum.join(ready, ","), all_ids: Enum.join(all, ","))

    ~H"""
    <section
      :if={@unwritten != []}
      id={@id}
      class="rounded-box border border-warning/40 bg-warning/5 p-4 text-sm"
    >
      <div class="mb-2 flex flex-wrap items-center gap-2">
        <h2 class="font-semibold">
          {ngettext(
            "1 tag change isn't in its file yet",
            "%{count} tag changes aren't in their files yet",
            length(@unwritten)
          )}
        </h2>
        <div :if={@can_edit} class="ml-auto flex gap-1">
          <button
            :if={@ready_ids != ""}
            id={"#{@id}-write-ready"}
            phx-click="write-unwritten"
            phx-value-ids={@ready_ids}
            class="btn btn-xs btn-primary"
          >
            Write the ready ones
          </button>
          <button
            id={"#{@id}-discard-all"}
            phx-click="discard-unwritten"
            phx-value-ids={@all_ids}
            data-confirm="Discard these edits? The files keep the tags they have."
            class="btn btn-xs btn-ghost"
          >
            Discard all
          </button>
        </div>
      </div>
      <p class="mb-2 text-base-content/70">
        The catalogue already shows these edits. Nothing is written until you choose to.
      </p>
      <ul class="divide-y divide-base-300">
        <li
          :for={%{change_file: cf, ready?: ready?} <- @unwritten}
          id={"unwritten-#{cf.id}"}
          data-status={cf.status}
          class="flex flex-wrap items-center gap-3 py-2"
        >
          <div class="min-w-0 flex-1">
            <p :if={@show_file} class="truncate font-mono text-xs">{cf.audio_file.relative_path}</p>
            <p class="text-xs">
              {cf.tag_change.summary} ·
              <span class={if(cf.status == :conflict, do: "text-error", else: "text-warning")}>
                {status_text(cf, ready?)}
              </span>
            </p>
          </div>
          <div :if={@can_edit} class="flex gap-1">
            <button
              :if={ready? or cf.status == :conflict}
              id={"write-#{cf.id}"}
              phx-click="write-unwritten"
              phx-value-ids={cf.id}
              class="btn btn-xs"
            >
              {if cf.status == :conflict, do: "Keep my edit", else: "Write"}
            </button>
            <button
              id={"discard-#{cf.id}"}
              phx-click="discard-unwritten"
              phx-value-ids={cf.id}
              class="btn btn-xs btn-ghost"
            >
              {if cf.status == :conflict, do: "Use the file's tags", else: "Discard"}
            </button>
          </div>
        </li>
      </ul>
    </section>
    """
  end

  defp status_text(%{status: :conflict, error: error}, _ready?), do: error
  defp status_text(_cf, true), do: "Ready to write"
  defp status_text(%{error: error}, false), do: "Not written: #{error}"

  @doc "Handles the shared events; returns the flash message."
  def handle_unwritten(event, ids, scope) do
    ids = String.split(ids, ",", trim: true)

    case event do
      "write-unwritten" ->
        {:ok, n} = Tagging.write_unwritten(scope, ids)
        ngettext("Writing 1 file.", "Writing %{count} files.", n)

      "discard-unwritten" ->
        {:ok, n} = Tagging.discard(scope, ids)
        ngettext("Discarded 1 edit.", "Discarded %{count} edits.", n)
    end
  end
end
