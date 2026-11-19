defmodule CantellaWeb.ProvenanceComponents do
  @moduledoc """
  Field values with where each came from (#150): a grey note under each
  value, from Tag History, with the previous value on hover and a link to
  the Tag Change.
  """
  use CantellaWeb, :html

  alias Cantella.{Editions, Tagging}

  attr :id, :string, required: true

  attr :rows, :list,
    required: true,
    doc:
      "`%{field, value, mixed, entry, lock, changed}`: entry from Provenance, lock a FieldLock, changed what the files now say"

  attr :can_edit, :boolean, default: false
  attr :track_id, :string, default: nil, doc: "for a Track's own fields"
  attr :release_id, :string, required: true

  def values_table(assigns) do
    ~H"""
    <table id={@id} class="w-full text-sm">
      <tbody class="divide-y divide-base-200">
        <tr
          :for={row <- @rows}
          id={"#{@id}-#{row.field}"}
          data-provenance={kind(row)}
          data-locked={to_string(row.lock != nil)}
        >
          <th class="w-1/3 py-1.5 pr-4 text-left align-top font-normal text-base-content/70 first-letter:uppercase">
            {Tagging.label(row.field)}
          </th>
          <td class="py-1.5 break-words">
            <p :if={row.value} class="font-medium">{row.value}</p>
            <p :if={!row.value} class="text-base-content/50">Empty</p>
            <.provenance_note entry={row.entry} mixed={row.mixed} />
            <div
              :if={row.lock && row.changed}
              id={"#{@id}-#{row.field}-changed"}
              class="mt-1 rounded bg-warning/10 p-2 text-xs"
            >
              <p>
                Locked as “{row.lock.value || "empty"}”, but the files now say “{row.changed ||
                  "empty"}”.
              </p>
              <div :if={@can_edit} class="mt-1 flex gap-2">
                <.link
                  id={"#{@id}-#{row.field}-put-back"}
                  navigate={~p"/releases/#{@release_id}/edit?#{[put_back: row.lock.id]}"}
                  class="btn btn-xs"
                >
                  Put it back
                </.link>
                <button
                  id={"#{@id}-#{row.field}-keep"}
                  type="button"
                  phx-click="keep-lock"
                  phx-value-lock={row.lock.id}
                  class="btn btn-ghost btn-xs"
                >
                  Keep the new value
                </button>
              </div>
            </div>
          </td>
          <td class="w-10 py-1.5 text-right align-top">
            <button
              :if={@can_edit}
              id={"#{@id}-#{row.field}-lock"}
              type="button"
              phx-click={if row.lock, do: "unlock-field", else: "lock-field"}
              phx-value-field={row.field}
              phx-value-track={@track_id}
              title={
                if row.lock, do: "Locked: Cantella won't suggest or change it. Unlock", else: "Lock"
              }
              aria-label={if row.lock, do: "Unlock", else: "Lock"}
              class={["btn btn-ghost btn-xs", !row.lock && "opacity-40 hover:opacity-100"]}
            >
              <.icon
                name={if row.lock, do: "hero-lock-closed", else: "hero-lock-open"}
                class="size-4"
              />
            </button>
            <.icon
              :if={!@can_edit and row.lock}
              name="hero-lock-closed"
              class="size-4 text-base-content/50"
            />
          </td>
        </tr>
      </tbody>
    </table>
    """
  end

  attr :entry, :map, default: nil
  attr :mixed, :boolean, default: false

  def provenance_note(%{mixed: true} = assigns) do
    ~H"""
    <p class="text-xs text-warning">Differs between files</p>
    """
  end

  def provenance_note(%{entry: nil} = assigns) do
    ~H"""
    <p class="text-xs text-base-content/50">From the files' tags</p>
    """
  end

  def provenance_note(assigns) do
    ~H"""
    <.link
      navigate={~p"/tags/changes/#{@entry.change_id}"}
      class="text-xs text-base-content/50 hover:underline"
      title={if @entry.previous, do: "Was: #{@entry.previous}", else: "Was empty"}
    >
      {note(@entry)}
    </.link>
    """
  end

  defp kind(%{mixed: true}), do: "mixed"
  defp kind(%{entry: nil}), do: "tags"
  defp kind(%{entry: entry}), do: entry.kind

  defp note(%{kind: :accepted} = e),
    do:
      "#{Enum.map_join(e.sources, " and ", &Editions.source_name/1)} · accepted by #{who(e)}, #{day(e)}"

  defp note(%{kind: :edited} = e), do: "Edited by #{who(e)}, #{day(e)}"
  defp note(%{kind: :outside} = e), do: "Changed outside Cantella, #{day(e)}"
  defp note(%{kind: :import} = e), do: "From an import, #{day(e)}"
  defp note(%{kind: :move} = e), do: "From a move by #{who(e)}, #{day(e)}"
  defp note(%{kind: :restored} = e), do: "Put back by #{who(e)}, #{day(e)}"

  defp who(%{user: %{username: name}}), do: name
  defp who(_entry), do: "Cantella"

  defp day(%{at: at}) do
    if at.year == Date.utc_today().year,
      do: Calendar.strftime(at, "%-d %b"),
      else: Calendar.strftime(at, "%-d %b %Y")
  end
end
