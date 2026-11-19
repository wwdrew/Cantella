defmodule CantellaWeb.ProvenanceComponents do
  @moduledoc """
  Field values with where each came from (#150): a grey note under each
  value, from Tag History, with the previous value on hover and a link to
  the Tag Change.
  """
  use CantellaWeb, :html

  alias Cantella.{Editions, Tagging}

  attr :id, :string, required: true
  attr :rows, :list, required: true, doc: "`%{field, value, mixed, entry}`, entry from Provenance"

  def values_table(assigns) do
    ~H"""
    <table id={@id} class="w-full text-sm">
      <tbody class="divide-y divide-base-200">
        <tr :for={row <- @rows} id={"#{@id}-#{row.field}"} data-provenance={kind(row)}>
          <th class="w-1/3 py-1.5 pr-4 text-left align-top font-normal text-base-content/70 first-letter:uppercase">
            {Tagging.label(row.field)}
          </th>
          <td class="py-1.5 break-words">
            <p :if={row.value} class="font-medium">{row.value}</p>
            <p :if={!row.value} class="text-base-content/50">Empty</p>
            <.provenance_note entry={row.entry} mixed={row.mixed} />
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
