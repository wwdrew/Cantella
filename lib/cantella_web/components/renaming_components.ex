defmodule CantellaWeb.RenamingComponents do
  @moduledoc "Previews and statuses for Renames (ADR-0010)."
  use CantellaWeb, :html

  alias Cantella.Library.FileType
  alias CantellaWeb.Format

  attr :plan, :map, required: true, doc: "from Renaming.plan/3 or Renaming.undo_plan/2"
  attr :action, :string, required: true, doc: "the button's text"
  attr :can_act, :boolean, default: true
  attr :undo, :boolean, default: false, doc: "whether it puts files back"
  attr :target, :any, default: nil, doc: "a LiveComponent to send the rename to"

  @doc """
  A Rename's preview: old → new path for each file, the other files that
  follow, what stays and why, and the button. Pages handle `\"rename\"`.
  """
  def rename_preview(assigns) do
    assigns =
      assign(assigns, :roots, assigns.plan.files |> Enum.map(& &1.root) |> Enum.uniq_by(& &1.id))

    ~H"""
    <section id="rename-preview" class="space-y-4">
      <div :if={@plan.files == [] and @plan.skipped == []} id="rename-nothing" class="alert text-sm">
        <.icon name="hero-check-circle" class="size-5" />
        Every file already has the name its pattern gives it.
      </div>

      <ul :if={@plan.notices != []} id="rename-notices" class="space-y-1 text-sm">
        <li :for={notice <- @plan.notices} class="flex items-center gap-2 text-info">
          <.icon name="hero-information-circle" class="size-4" /> {notice}
        </li>
      </ul>

      <div :if={@plan.files != []} id="rename-files">
        <h2 class="mb-2 font-semibold">
          {if @undo,
            do: ngettext("1 file goes back", "%{count} files go back", length(@plan.files)),
            else:
              ngettext(
                "1 file will be renamed",
                "%{count} files will be renamed",
                length(@plan.files)
              )}
          <span :if={@plan.unchanged > 0} class="font-normal text-muted">
            · {ngettext("1 already named", "%{count} already named", @plan.unchanged)}
          </span>
        </h2>
        <ul class="row-list">
          <li
            :for={entry <- @plan.files}
            class="px-4 py-2 font-mono text-xs"
            data-file={entry.file.id}
          >
            <p class="text-faint">
              {entry.from}
              <span class="badge badge-ghost badge-xs ml-1 font-sans">
                {Format.file_type(FileType.of(entry.file))}
              </span>
              <span :if={length(@roots) > 1} class="font-sans">· {entry.root.name}</span>
            </p>
            <p>→ {entry.to}</p>
          </li>
        </ul>
      </div>

      <div :if={@plan.others != []} id="rename-others">
        <h2 class="mb-2 font-semibold">
          {ngettext("1 other file follows", "%{count} other files follow", length(@plan.others))}
        </h2>
        <ul class="row-list">
          <li :for={entry <- @plan.others} class="px-4 py-2 font-mono text-xs">
            <p class="text-faint">{entry.from}</p>
            <p>→ {entry.to}</p>
          </li>
        </ul>
      </div>

      <div :if={@plan.skipped != []} id="rename-skipped">
        <h2 class="mb-2 font-semibold text-warning">
          {ngettext(
            "1 file stays where it is",
            "%{count} files stay where they are",
            length(@plan.skipped)
          )}
        </h2>
        <ul class="divide-y divide-base-300 rounded-box border border-warning/40">
          <li :for={entry <- @plan.skipped} class="px-4 py-2 text-xs">
            <p class="font-mono">{entry.from}</p>
            <p class="text-warning">{entry.reason}</p>
          </li>
        </ul>
      </div>

      <div :if={@can_act and @plan.files ++ @plan.others != []} class="flex justify-end">
        <button
          id="rename-files-button"
          phx-click="rename"
          phx-target={@target}
          class="btn btn-primary"
        >
          {@action}
        </button>
      </div>
    </section>
    """
  end

  attr :rename, :map, required: true

  @doc "A Rename's kind, as a badge."
  def rename_kind(assigns) do
    ~H"""
    <span class={["badge badge-sm", @rename.kind == :undo && "badge-ghost"]}>
      {if @rename.kind == :undo, do: "Undo", else: "Rename"}
    </span>
    """
  end

  @doc """
  How a Rename's Audio Files went, and the other files that followed:
  e.g. "9 renamed · 5 other files".
  """
  def rename_counts(rename) do
    {audio, others} = Enum.split_with(rename.files, & &1.audio_file_id)

    counts =
      audio
      |> Enum.frequencies_by(& &1.status)
      |> Enum.sort()
      |> Enum.map(fn {status, n} -> "#{n} #{status}" end)

    others = Enum.count(others, &(&1.status == :renamed))

    others =
      if others > 0, do: [ngettext("1 other file", "%{count} other files", others)], else: []

    Enum.join(counts ++ others, " · ")
  end
end
