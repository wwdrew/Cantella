defmodule CantellaWeb.EventHandlers.Unwritten do
  @moduledoc """
  The write and discard buttons of an unwritten-edits list, shared by the
  pages that show one.
  """
  use Gettext, backend: CantellaWeb.Gettext

  alias Cantella.Tagging

  @doc "Writes or discards the unwritten edits a page lists; answers the message to flash."
  def handle(event, ids, scope) do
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
