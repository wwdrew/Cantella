defmodule CantellaWeb.BoxSetComponents do
  @moduledoc "Box sets as the Artist, Albums and Box sets pages show them."
  use CantellaWeb, :html

  alias Cantella.BoxSets

  attr :box, :map, required: true, doc: "with its releases"

  @doc "One box: a single line that opens to show what's inside."
  def box_set(assigns) do
    ~H"""
    <details id={"box-#{@box.id}"} class="group panel">
      <summary class="flex cursor-pointer list-none items-center gap-3 [&::-webkit-details-marker]:hidden">
        <.icon name="hero-archive-box" class="size-5 text-primary" />
        <span class="font-semibold">{@box.name}</span>
        <span class="text-xs text-muted">
          {if @box.catalog_number, do: "#{@box.catalog_number} · "}{ngettext(
            "1 album",
            "%{count} albums",
            length(@box.releases)
          )}
        </span>
        <.icon
          name="hero-chevron-down-mini"
          class="ml-auto size-4 transition-transform group-[:not([open])]:-rotate-90"
        />
      </summary>
      <ul class="mt-3 space-y-1 text-sm">
        <li :for={release <- @box.releases} class="flex flex-wrap gap-x-2">
          <.link navigate={~p"/releases/#{release.id}"} class="link link-hover">
            {release.title}
          </.link>
          <span :if={release.year} class="text-muted">{release.year}</span>
        </li>
      </ul>
      <.link navigate={~p"/box-sets/#{@box.id}"} class="btn btn-xs btn-ghost mt-2">
        Open the box set
      </.link>
    </details>
    """
  end

  attr :suggestions, :list, required: true
  attr :can_edit, :boolean, required: true

  @doc "Folders that look like boxes, to say yes or no to."
  def box_suggestions(assigns) do
    ~H"""
    <div
      :for={{s, i} <- Enum.with_index(@suggestions)}
      id={"box-suggestion-#{i}"}
      class="alert text-sm"
    >
      <.icon name="hero-archive-box" class="size-5" />
      <div class="min-w-0">
        <p class="font-medium">Is {s.name} a box set?</p>
        <p class="text-muted">
          {ngettext("1 album", "%{count} albums", length(s.releases))} in one folder share {s.catalog_number}: {Enum.map_join(
            s.releases,
            ", ",
            & &1.title
          )}.
        </p>
        <p class="truncate font-mono text-xs text-faint">{s.folder}</p>
      </div>
      <span :if={@can_edit} class="flex gap-1">
        <button phx-click="box-confirm" phx-value-folder={s.folder} class="btn btn-xs btn-primary">
          Yes, it's a box set
        </button>
        <button phx-click="box-dismiss" phx-value-folder={s.folder} class="btn btn-xs btn-ghost">
          No
        </button>
      </span>
    </div>
    """
  end

  @doc """
  Handles the suggestion buttons: the flash to show, and the new box's page
  to go on to, where it's matched and named in the tags.
  """
  def answer("box-confirm", scope, folder) do
    case BoxSets.confirm(scope, folder) do
      {:ok, box} -> {:info, "#{box.name} is now a box set.", ~p"/box-sets/#{box.id}"}
      {:error, message} when is_binary(message) -> {:error, message, nil}
      {:error, _} -> {:error, "That couldn't be done.", nil}
    end
  end

  def answer("box-dismiss", scope, folder) do
    case BoxSets.dismiss(scope, folder) do
      :ok -> {:info, "It won't be suggested again.", nil}
      {:error, _} -> {:error, "That couldn't be done.", nil}
    end
  end
end
