defmodule CantellaWeb.TaggingComponents do
  @moduledoc """
  Unwritten Tag Changes and their actions, shared by the release and file
  pages. The pages handle `"write-unwritten"` and `"discard-unwritten"`
  with `%{"ids" => comma-separated TagChangeFile ids}`.
  """
  use CantellaWeb, :html

  alias Cantella.Tagging

  import CantellaWeb.SuggestionComponents, only: [uuid?: 1, short: 1]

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
      <p class="mb-2 text-subtle">
        The catalogue already shows these edits.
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

  attr :plan, :map, required: true
  attr :target, :any, default: nil, doc: "a LiveComponent to send Back and Write to"
  attr :back, :string, default: "Back"

  @doc """
  A plan's preview: notices, every file's field diffs (or the Tag Snapshot
  it goes back to), the files that can't be written, and Back / Write.
  Pages handle `\"back\"` and `\"write\"`.
  """
  def tag_preview(assigns) do
    ~H"""
    <section id="tag-preview" class="space-y-4">
      <div
        :if={
          @plan.files == [] and @plan.unwritable == [] and Map.get(@plan, :discard, []) == [] and
            Map.get(@plan, :folder, []) == []
        }
        class="alert text-sm"
      >
        Nothing to change: every file already has these values.
      </div>

      <p :if={Map.get(@plan, :discard, []) != []} id="preview-discard" class="text-sm">
        {ngettext(
          "1 edit that never reached its file will be discarded.",
          "%{count} edits that never reached their files will be discarded.",
          length(@plan.discard)
        )}
      </p>

      <div :if={Map.get(@plan, :blocked)} id="preview-blocked" class="alert alert-error text-sm">
        <.icon name="hero-no-symbol" class="size-5" /> {@plan.blocked}
      </div>

      <ul :if={Map.get(@plan, :warnings, []) != []} id="preview-warnings" class="space-y-1 text-sm">
        <li :for={warning <- @plan.warnings} class="flex items-center gap-2 text-warning">
          <.icon name="hero-exclamation-triangle" class="size-4" /> {warning}
        </li>
      </ul>

      <ul :if={@plan.notices != []} id="preview-notices" class="space-y-1 text-sm">
        <li :for={notice <- @plan.notices} class="flex items-center gap-2 text-info">
          <.icon name="hero-information-circle" class="size-4" /> {notice}
        </li>
      </ul>

      <.file_changes :if={@plan.files != []} plan={@plan} />

      <div :if={Map.get(@plan, :folder, []) != []} id="preview-folder">
        <h2 class="mb-2 font-semibold">
          {ngettext(
            "1 folder image will change",
            "%{count} folder images will change",
            length(@plan.folder)
          )}
        </h2>
        <ul class="row-list">
          <li :for={step <- @plan.folder} class="px-4 py-2 text-sm" data-path={step["path"]}>
            <p class="font-mono text-xs text-subtle">{step["path"]}</p>
            <p class="mt-1">{folder_step(step)}</p>
          </li>
        </ul>
      </div>

      <div :if={@plan.unwritable != []} id="preview-unwritable">
        <h2 class="mb-2 font-semibold text-warning">
          {ngettext(
            "1 file can't be written",
            "%{count} files can't be written",
            length(@plan.unwritable)
          )}
        </h2>
        <ul class="divide-y divide-base-300 rounded-box border border-warning/40">
          <li :for={entry <- @plan.unwritable} class="px-4 py-2 text-sm">
            <p class="font-mono text-xs">
              {entry.file.relative_path} · <span class="font-sans text-warning">{entry.reason}</span>
            </p>
          </li>
        </ul>
      </div>

      <div class="flex justify-end gap-2">
        <button id="back-to-editor" phx-click="back" phx-target={@target} class="btn btn-ghost">
          {@back}
        </button>
        <button
          :if={
            !Map.get(@plan, :blocked) and
              (@plan.files != [] or @plan.unwritable != [] or Map.get(@plan, :discard, []) != [] or
                 Map.get(@plan, :folder, []) != [])
          }
          id="write-tags"
          phx-click="write"
          phx-target={@target}
          class="btn btn-primary"
        >
          {cond do
            @plan.files != [] -> "Write tags"
            Map.get(@plan, :folder, []) != [] -> "Write images"
            true -> "Keep the edit"
          end}
        </button>
      </div>
    </section>
    """
  end

  defp folder_step(%{"from" => nil}), do: "Written: a new folder image"
  defp folder_step(%{"to" => nil}), do: "Removed (Cantella keeps a copy)"
  defp folder_step(_step), do: "Replaced (Cantella keeps a copy of the old one)"

  # Fields that are only codes: nothing anyone reads to decide.
  @codes [
    :acoustid_id,
    :recording_mbid,
    :release_track_mbid,
    :release_mbid,
    :release_group_mbid,
    :artist_mbid,
    :album_artist_mbid,
    :discogs_release_id,
    :discogs_master_id
  ]

  attr :plan, :map, required: true

  # What every file gets is said once; each file then lists only its own.
  defp file_changes(assigns) do
    shared = shared_fields(assigns.plan.files)
    folder = common_folder(assigns.plan.files)

    files =
      Enum.map(assigns.plan.files, fn entry ->
        {codes, rest} = split_codes(entry, shared, length(assigns.plan.files))
        %{entry: entry, codes: codes, rest: rest}
      end)

    assigns =
      assign(assigns,
        shared: shared,
        folder: folder,
        coded: Enum.filter(files, &(&1.codes != %{})),
        # Files with something of their own to say, and the rest.
        own: Enum.filter(files, &own_changes?/1),
        same: Enum.reject(files, &own_changes?/1)
      )

    ~H"""
    <div class="space-y-2">
      <h2 class="font-semibold">
        {ngettext("1 file will change", "%{count} files will change", length(@plan.files))}
        <span :if={@plan.unchanged > 0} class="font-normal text-muted">
          · {ngettext("1 already up to date", "%{count} already up to date", @plan.unchanged)}
        </span>
      </h2>
      <p :if={@folder != "."} class="font-mono text-xs text-faint">{@folder}</p>

      <div :if={@shared != %{}} id="preview-shared" class="panel text-sm">
        <p class="text-xs font-semibold uppercase tracking-wider text-faint">
          On every one of these files
        </p>
        <.diffs fields={@shared} heading />
      </div>

      <details :if={@coded != []} id="preview-codes" class="text-sm">
        <summary class="cursor-pointer text-muted">
          {ngettext(
            "1 file also gets its own catalogue IDs",
            "%{count} files also get their own catalogue IDs",
            length(@coded)
          )}
        </summary>
        <ul class="row-list mt-1">
          <li :for={file <- @coded} class="px-4 py-2" data-codes={file.entry.file.id}>
            <p class="text-xs text-subtle">
              {Path.relative_to(file.entry.file.relative_path, @folder)}
            </p>
            <.diffs fields={file.codes} />
          </li>
        </ul>
      </details>

      <ul :if={@own != []} class="row-list">
        <.file_row :for={file <- @own} file={file} folder={@folder} />
      </ul>

      <details :if={@same != []} id="preview-same" class="text-sm">
        <summary class="cursor-pointer text-muted">
          {if @own == [],
            do: ngettext("Show the file", "Show the %{count} files", length(@same)),
            else:
              ngettext(
                "1 more file with only the changes above",
                "%{count} more files with only the changes above",
                length(@same)
              )}
        </summary>
        <ul class="row-list mt-1">
          <.file_row :for={file <- @same} file={file} folder={@folder} />
        </ul>
      </details>
    </div>
    """
  end

  defp own_changes?(%{entry: entry, rest: rest}), do: rest != %{} or not is_nil(entry[:restore])

  attr :file, :map, required: true
  attr :folder, :string, required: true

  defp file_row(assigns) do
    ~H"""
    <li class="px-4 py-2 text-sm" data-file={@file.entry.file.id}>
      <p class="text-xs text-subtle" title={@file.entry.file.relative_path}>
        {Path.relative_to(@file.entry.file.relative_path, @folder)}
        <span class="badge badge-ghost badge-xs ml-1">
          {CantellaWeb.Format.file_type(Cantella.Library.FileType.of(@file.entry.file))}
        </span>
      </p>
      <p :if={@file.entry[:restore]} class="mt-1 text-subtle">
        Goes back exactly to its Tag Snapshot from {CantellaWeb.Format.datetime(
          @file.entry.restore.inserted_at
        )}
      </p>
      <.diffs :if={!@file.entry[:restore]} fields={@file.rest} />
    </li>
    """
  end

  # A file's own changes, with codes it didn't have set apart when there are
  # several files. Replacing a code stays in sight.
  defp split_codes(%{restore: restore}, _shared, _count) when not is_nil(restore),
    do: {%{}, %{}}

  defp split_codes(entry, shared, count) do
    own = Map.drop(entry.fields, Map.keys(shared))

    {codes, rest} =
      Enum.split_with(own, fn {field, {old, _new}} ->
        count > 1 and field in @codes and is_nil(Tagging.shown(field, old))
      end)

    {Map.new(codes), Map.new(rest)}
  end

  # The changes identical on every file; none for a single file.
  defp shared_fields([first, _ | _] = files) do
    if Enum.any?(files, & &1[:restore]) do
      %{}
    else
      Map.filter(first.fields, fn {field, change} ->
        Enum.all?(files, &(&1.fields[field] == change))
      end)
    end
  end

  defp shared_fields(_files), do: %{}

  defp common_folder(files) do
    files
    |> Enum.map(&(&1.file.relative_path |> Path.dirname() |> Path.split()))
    |> Enum.reduce(fn parts, common ->
      common
      |> Enum.zip(parts)
      |> Enum.take_while(fn {a, b} -> a == b end)
      |> Enum.map(&elem(&1, 0))
    end)
    |> case do
      [] -> "."
      parts -> Path.join(parts)
    end
  end

  attr :fields, :map, required: true
  attr :heading, :boolean, default: false

  # Tag, what's there now, what it will be: in columns.
  defp diffs(assigns) do
    ~H"""
    <dl
      :if={@fields != %{}}
      class="mt-1 grid grid-cols-[12rem_minmax(0,1fr)_minmax(0,1.4fr)] gap-x-3 gap-y-1"
    >
      <%= if @heading do %>
        <dt class="text-xs text-faint">Tag</dt>
        <dd class="text-xs text-faint">Now</dd>
        <dd class="text-xs text-faint">Will be</dd>
      <% end %>
      <%= for {field, {old, new}} <- Enum.sort_by(@fields, &field_order(elem(&1, 0))) do %>
        <dt class="capitalize text-muted"><.tag_name field={field} /></dt>
        <dd class="min-w-0 break-words text-muted">
          <%= if old = Tagging.shown(field, old) do %>
            <span class={uuid?(old) && "font-mono text-xs"} title={old}>{short(old)}</span>
          <% else %>
            <span class="text-faint">—</span>
          <% end %>
        </dd>
        <dd class="min-w-0 break-words">
          <%= if new = Tagging.shown(field, new) do %>
            <span class={["font-medium", uuid?(new) && "font-mono text-xs"]} title={new}>
              {short(new)}
            </span>
          <% else %>
            <span class="font-medium text-warning">removed</span>
          <% end %>
        </dd>
      <% end %>
    </dl>
    """
  end

  defp field_order(field),
    do: Enum.find_index(Tagging.fields(), &(&1 == field))

  attr :change, :map, required: true

  @doc "A small badge naming what kind of Tag Change it is."
  def change_kind(assigns) do
    ~H"""
    <span class={["badge badge-sm whitespace-nowrap", kind_class(@change.kind)]}>
      {kind_label(@change.kind)}
    </span>
    """
  end

  defp kind_label(:release_edit), do: "Edit"
  defp kind_label(:artist_edit), do: "Artist edit"
  defp kind_label(:move), do: "Move"
  defp kind_label(:add_files), do: "Added files"
  defp kind_label(:undo), do: "Undo"
  defp kind_label(:revert), do: "Revert"
  defp kind_label(:restore), do: "Restore"
  defp kind_label(:outside_edit), do: "Outside edit"
  defp kind_label(:artwork), do: "Artwork"
  defp kind_label(:copy_update), do: "Copy update"
  defp kind_label(:replaygain), do: "ReplayGain"
  defp kind_label(:import), do: "Import"
  defp kind_label(:identify), do: "Identify"
  defp kind_label(:bulk_edit), do: "Bulk edit"

  defp kind_class(:outside_edit), do: "badge-info badge-soft"
  defp kind_class(kind) when kind in [:undo, :revert, :restore], do: "badge-secondary badge-soft"
  defp kind_class(_kind), do: "badge-primary badge-soft"
end
