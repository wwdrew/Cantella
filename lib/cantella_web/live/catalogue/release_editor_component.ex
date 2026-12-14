defmodule CantellaWeb.Catalogue.ReleaseEditorComponent do
  @moduledoc """
  Editing a Release's tags in place on its page (ADR-0009, #169): the
  form, then a preview of what each file will get, then approval, which
  queues writing. Opened with `use` (`label,country:musicbrainz`) it goes
  straight to the preview of accepting those Suggested values; with
  `put_back` (a Lock's id) to the preview of writing a locked value back.
  Tells its page when it's done with `{:editor_closed, :written | :cancelled, message}`.

  With `inline` it's only the preview, drawn where the suggestions were
  ticked, and says `{:preview_closed, message}` instead.
  """
  use CantellaWeb, :live_component

  alias Cantella.Tagging
  alias Cantella.Tagging.Locks
  alias Cantella.Library.FileType
  alias CantellaWeb.Format
  import CantellaWeb.TaggingComponents, only: [tag_preview: 1]

  @impl true
  def update(assigns, socket) do
    socket = assign(socket, assigns)

    if socket.assigns[:editor] && socket.assigns.editor.release.id == assigns.release_id &&
         socket.assigns[:opened] == {assigns[:use], assigns[:put_back]} do
      {:ok, socket}
    else
      {:ok, open(socket)}
    end
  end

  defp open(socket) do
    %{scope: scope, release_id: id} = socket.assigns

    case Tagging.editor(scope, id) do
      {:ok, editor} ->
        socket
        |> assign(
          editor: editor,
          params: initial_params(editor),
          forced: MapSet.new(),
          locks: Locks.for_release(editor.release.id),
          plan: nil,
          accepted: %{},
          opened: {socket.assigns[:use], socket.assigns[:put_back]}
        )
        |> preview_from_params()

      {:error, _} ->
        send(self(), {:editor_closed, :cancelled, nil})
        socket
    end
  end

  defp preview_from_params(%{assigns: %{use: use}} = socket) when use not in [nil, ""] do
    %{scope: scope, editor: editor} = socket.assigns

    wanted = Cantella.Suggestions.parse_wanted(use)
    edits = Cantella.Suggestions.edits(editor.release, wanted)
    tracks = Cantella.Suggestions.track_edits(editor.release, wanted)

    if edits == %{} and tracks == %{} do
      send(self(), {:editor_flash, :error, "Those suggestions no longer apply."})
      if socket.assigns[:inline], do: send(self(), {:preview_closed, nil})
      socket
    else
      {:ok, plan} = Tagging.plan(scope, editor.release, %{release: edits, tracks: tracks})
      assign(socket, plan: plan, accepted: Cantella.Suggestions.accepted(editor.release, wanted))
    end
  end

  # A locked field another tool changed (#150): preview writing its
  # locked value back, past the lock.
  defp preview_from_params(%{assigns: %{put_back: lock_id}} = socket)
       when lock_id not in [nil, ""] do
    %{scope: scope, editor: editor} = socket.assigns

    case Locks.get(lock_id) do
      %{release_id: release_id} = lock when release_id == editor.release.id ->
        field = String.to_existing_atom(lock.field)
        value = put_back_value(field, lock.value)

        edits =
          if lock.track_id,
            do: %{release: %{}, tracks: %{lock.track_id => %{field => value}}},
            else: %{release: %{field => value}, tracks: %{}}

        {:ok, plan} = Tagging.plan(scope, editor.release, edits, ignore_locks: true)
        assign(socket, plan: plan, accepted: %{})

      _ ->
        send(self(), {:editor_flash, :error, "That lock is gone."})
        socket
    end
  end

  defp preview_from_params(socket), do: socket

  # A lock holds the value as shown: "3 of 12", "Yes", "Jazz Metal, Avant-garde".
  defp put_back_value(_field, nil), do: nil
  defp put_back_value(:compilation, shown), do: shown == "Yes"
  defp put_back_value(:genre, shown), do: parse(:genre, shown)

  defp put_back_value(field, shown) when field in [:track, :disc] do
    case Integer.parse(shown) do
      {n, _} -> n
      :error -> nil
    end
  end

  defp put_back_value(_field, shown), do: shown

  @impl true
  def handle_event("change", %{"release" => release, "tracks" => tracks}, socket) do
    {:noreply, assign(socket, :params, %{"release" => release, "tracks" => tracks})}
  end

  # Writes a Mixed field's current value to every file, even unchanged.
  def handle_event("resolve", %{"field" => field}, socket) do
    {:noreply, update(socket, :forced, &MapSet.put(&1, field))}
  end

  def handle_event("preview", %{"release" => release, "tracks" => tracks}, socket) do
    %{scope: scope, editor: editor} = socket.assigns
    params = %{"release" => release, "tracks" => tracks}
    edits = edits(editor, params, socket.assigns.forced)
    {:ok, plan} = Tagging.plan(scope, editor.release, edits)
    # Edited by hand: no longer just the suggestions accepted.
    {:noreply, socket |> assign(:params, params) |> assign(plan: plan, accepted: %{})}
  end

  def handle_event("back", _params, %{assigns: %{inline: true}} = socket) do
    send(self(), {:preview_closed, nil})
    {:noreply, socket}
  end

  def handle_event("back", _params, socket), do: {:noreply, assign(socket, :plan, nil)}

  def handle_event("unlock", %{"field" => name} = params, socket) do
    %{scope: scope, editor: editor} = socket.assigns

    case params["track"] do
      track_id when track_id in [nil, ""] ->
        field = Enum.find(Locks.release_fields(), &(to_string(&1) == name))
        Locks.unlock(scope, editor.release.id, field)

      track_id ->
        field = Enum.find(Locks.track_fields(), &(to_string(&1) == name))
        Locks.unlock_track(scope, track_id, field)
    end

    {:noreply, assign(socket, :locks, Locks.for_release(editor.release.id))}
  end

  def handle_event("write", _params, socket) do
    %{scope: scope, editor: editor, plan: plan} = socket.assigns
    accepted = socket.assigns.accepted

    {:ok, _change} =
      Tagging.create_change(scope, editor.release, plan,
        details: if(accepted == %{}, do: %{}, else: %{"accepted" => accepted})
      )

    message =
      case {plan.files, plan.unwritable} do
        {files, []} ->
          "Writing tags to #{length(files)} files."

        {[], unwritable} ->
          "Kept your edit. #{length(unwritable)} files can't be written yet; they're listed below."

        {files, unwritable} ->
          "Writing tags to #{length(files)} files. #{length(unwritable)} can't be written yet."
      end

    if socket.assigns[:inline],
      do: send(self(), {:preview_closed, message}),
      else: send(self(), {:editor_closed, :written, message})

    {:noreply, socket}
  end

  def handle_event("cancel", _params, socket) do
    send(self(), {:editor_closed, :cancelled, nil})
    {:noreply, socket}
  end

  ## Form values

  defp initial_params(editor) do
    %{
      "release" =>
        Map.new(Tagging.release_fields(), &{to_string(&1), input(&1, editor.values[&1].value)}),
      "tracks" =>
        Map.new(editor.tracks, fn %{track: track, values: values} ->
          {track.id,
           Map.new(Tagging.track_fields(), &{to_string(&1), input(&1, values[&1].value)})}
        end)
    }
  end

  defp input(:genre, genres), do: Enum.join(genres || [], ", ")
  defp input(:compilation, value), do: to_string(value == true)
  defp input(field, {n, _total}) when field in [:track, :disc], do: (n && to_string(n)) || ""
  defp input(_field, value), do: value || ""

  defp parse(:genre, text),
    do: text |> String.split(",") |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))

  defp parse(:compilation, value), do: value == "true"

  defp parse(field, text) when field in [:track, :disc] do
    case Integer.parse(String.trim(text || "")) do
      {n, ""} when n > 0 -> n
      _ -> nil
    end
  end

  defp parse(_field, text), do: String.trim(text || "")

  # Only what the Editor changed, plus Mixed fields they chose to resolve.
  defp edits(editor, params, forced) do
    initial = initial_params(editor)

    release =
      for field <- Tagging.release_fields(),
          name = to_string(field),
          params["release"][name] != initial["release"][name] or MapSet.member?(forced, name),
          into: %{},
          do: {field, parse(field, params["release"][name])}

    tracks =
      for %{track: track} <- editor.tracks,
          changes =
            for(
              field <- Tagging.track_fields(),
              name = to_string(field),
              params["tracks"][track.id][name] != initial["tracks"][track.id][name] or
                MapSet.member?(forced, "#{track.id}:#{name}"),
              into: %{},
              do: {field, parse(field, params["tracks"][track.id][name])}
            ),
          changes != %{},
          into: %{},
          do: {track.id, changes}

    %{release: release, tracks: tracks}
  end

  ## Rendering

  @impl true
  def render(%{inline: true} = assigns) do
    ~H"""
    <section id="inline-preview" phx-hook=".ShowPreview" class="border-t border-base-300 pt-3">
      <script :type={Phoenix.LiveView.ColocatedHook} name=".ShowPreview">
        export default {
          mounted() {
            requestAnimationFrame(() => this.el.scrollIntoView({ behavior: "smooth", block: "nearest" }))
          }
        }
      </script>
      <.tag_preview :if={@plan} plan={@plan} target={@myself} back="Cancel" />
    </section>
    """
  end

  def render(assigns) do
    ~H"""
    <section
      id="release-editor-panel"
      phx-hook=".FocusTrack"
      data-track={@focus_track}
      class="panel animate-rise space-y-4"
    >
      <script :type={Phoenix.LiveView.ColocatedHook} name=".FocusTrack">
        export default {
          mounted() {
            const id = this.el.dataset.track
            const row = id && document.getElementById("edit-track-" + id)
            if (!row) return
            requestAnimationFrame(() => {
              row.scrollIntoView({ behavior: "smooth", block: "center" })
              row.querySelector("input")?.focus({ preventScroll: true })
            })
          }
        }
      </script>
      <div class="flex items-center justify-between gap-2">
        <h2 class="font-semibold">Edit tags</h2>
        <button
          id="close-editor"
          type="button"
          phx-click="cancel"
          phx-target={@myself}
          class="btn btn-ghost btn-xs btn-square"
          aria-label="Close the editor"
        >
          <.icon name="hero-x-mark" class="size-4" />
        </button>
      </div>
      <p class="text-sm text-muted">
        Written to every file of this Release, including its Copies, after you've checked a preview.
      </p>

      <.form
        :if={!@plan}
        for={%{}}
        id="release-editor"
        phx-change="change"
        phx-submit="preview"
        phx-target={@myself}
        class="space-y-6"
      >
        <section class="grid gap-x-4 sm:grid-cols-2">
          <.dates_note class="mb-2 sm:col-span-2" />
          <.field_input
            :for={field <- Tagging.release_fields()}
            field={field}
            name={"release[#{field}]"}
            value={@params["release"][to_string(field)]}
            info={@editor.values[field]}
            forced={MapSet.member?(@forced, to_string(field))}
            resolve={to_string(field)}
            locked={Map.has_key?(@locks.release, field)}
            target={@myself}
          />
        </section>

        <section>
          <h2 class="mb-2 font-semibold">Tracks</h2>
          <div class="overflow-x-auto rounded-box border border-base-300">
            <table id="track-editor" class="table table-sm">
              <thead>
                <tr>
                  <th class="w-16" title={Tagging.help(:disc)}>Disc</th>
                  <th class="w-16" title={Tagging.help(:track)}>Track</th>
                  <th title={Tagging.help(:title)}>Title</th>
                  <th title={Tagging.help(:artist)}>Artist</th>
                  <th title={Tagging.help(:artist_sort)}>Artist sort</th>
                  <th title={Tagging.help(:composer)}>Composer</th>
                  <th class="w-36" title={Tagging.help(:isrc)}>ISRC</th>
                </tr>
              </thead>
              <tbody>
                <tr
                  :for={%{track: track, values: values} <- @editor.tracks}
                  id={"edit-track-#{track.id}"}
                >
                  <td
                    :for={
                      field <- [
                        :disc,
                        :track,
                        :title,
                        :artist,
                        :artist_sort,
                        :composer,
                        :isrc
                      ]
                    }
                    class="align-top"
                  >
                    <input
                      type="text"
                      name={"tracks[#{track.id}][#{field}]"}
                      value={@params["tracks"][track.id][to_string(field)]}
                      aria-label={"#{Tagging.label(field)} for #{track.title}"}
                      readonly={track_locked?(@locks, track.id, field)}
                      class={[
                        "input input-sm w-full",
                        field in [:disc, :track] && "tabular-nums",
                        field == :isrc && "font-mono uppercase",
                        track_locked?(@locks, track.id, field) && "input-disabled"
                      ]}
                    />
                    <button
                      :if={track_locked?(@locks, track.id, field)}
                      id={"unlock-#{track.id}-#{field}"}
                      type="button"
                      phx-click="unlock"
                      phx-target={@myself}
                      phx-value-field={field}
                      phx-value-track={track.id}
                      class="link mt-1 text-xs"
                    >
                      <.icon name="hero-lock-closed" class="size-3" /> Unlock to edit
                    </button>
                    <.mixed
                      info={values[field]}
                      field={field}
                      resolve={"#{track.id}:#{field}"}
                      forced={MapSet.member?(@forced, "#{track.id}:#{field}")}
                      target={@myself}
                    />
                  </td>
                </tr>
              </tbody>
            </table>
          </div>
        </section>

        <details
          :if={@editor.other_tags != []}
          id="other-tags"
          class="panel"
        >
          <summary class="cursor-pointer font-semibold">
            Other tags <span class="font-normal text-muted">· kept exactly as they are</span>
          </summary>
          <dl class="mt-3 grid gap-x-6 gap-y-1 text-sm sm:grid-cols-[12rem_1fr]">
            <%= for tag <- @editor.other_tags do %>
              <dt class="truncate font-mono text-xs text-subtle">{tag.key}</dt>
              <dd class="min-w-0">
                <p :for={value <- tag.values} class="truncate" title={value.value}>
                  {value.value}
                  <span :if={length(tag.values) > 1} class="text-xs text-faint">
                    · {ngettext("1 file", "%{count} files", value.files)}
                  </span>
                </p>
              </dd>
            <% end %>
          </dl>
        </details>

        <div class="flex justify-end gap-2">
          <button
            id="cancel-editor"
            type="button"
            phx-click="cancel"
            phx-target={@myself}
            class="btn btn-ghost"
          >
            Cancel
          </button>
          <button id="preview-changes" class="btn btn-primary">Preview changes</button>
        </div>
      </.form>

      <.tag_preview :if={@plan} plan={@plan} target={@myself} />
    </section>
    """
  end

  attr :field, :atom, required: true
  attr :name, :string, required: true
  attr :value, :string, required: true
  attr :info, :map, required: true
  attr :forced, :boolean, required: true
  attr :resolve, :string, required: true
  attr :locked, :boolean, default: false
  attr :target, :any, required: true

  defp field_input(%{field: :compilation} = assigns) do
    ~H"""
    <div class="fieldset mb-2">
      <input type="hidden" name={@name} value="false" />
      <label class="label cursor-pointer gap-2">
        <input
          type="checkbox"
          id="release-compilation"
          name={@name}
          value="true"
          checked={@value == "true"}
          disabled={@locked}
          class="checkbox checkbox-sm"
        />
        <span title={Tagging.help(:compilation)}>Compilation (tracks by different artists)</span>
      </label>
      <.unlock :if={@locked} field={@field} target={@target} />
      <.mixed info={@info} field={@field} resolve={@resolve} forced={@forced} target={@target} />
    </div>
    """
  end

  defp field_input(assigns) do
    ~H"""
    <div class="fieldset mb-2">
      <label for={"release-#{@field}"} class="label mb-1 capitalize">
        <.tag_name field={@field} />
      </label>
      <input
        type="text"
        id={"release-#{@field}"}
        name={@name}
        value={@value}
        placeholder={placeholder(@field)}
        readonly={@locked}
        class={["input w-full", @locked && "input-disabled"]}
      />
      <.unlock :if={@locked} field={@field} target={@target} />
      <.mixed info={@info} field={@field} resolve={@resolve} forced={@forced} target={@target} />
    </div>
    """
  end

  attr :field, :atom, required: true
  attr :target, :any, required: true

  defp unlock(assigns) do
    ~H"""
    <button
      id={"unlock-#{@field}"}
      type="button"
      phx-click="unlock"
      phx-target={@target}
      phx-value-field={@field}
      class="link mt-1 text-left text-xs"
    >
      <.icon name="hero-lock-closed" class="size-3" /> Locked. Unlock to edit
    </button>
    """
  end

  defp track_locked?(locks, track_id, field),
    do: Map.has_key?(locks.tracks[track_id] || %{}, field)

  defp placeholder(:genre), do: "Jazz Metal, Avant-garde"
  defp placeholder(field) when field in [:date, :original_date], do: "2010 or 2010-01-25"
  defp placeholder(:catalog_number), do: "INDIE045CD"
  defp placeholder(:media), do: "CD, Vinyl or Digital Media"
  defp placeholder(:country), do: "NO"
  defp placeholder(_field), do: nil

  attr :info, :map, required: true
  attr :field, :atom, required: true
  attr :resolve, :string, required: true
  attr :forced, :boolean, required: true
  attr :target, :any, required: true

  # Files disagree: show each value and which files hold it.
  defp mixed(assigns) do
    ~H"""
    <div :if={length(@info.variants) > 1} class="mixed mt-1 text-xs text-warning">
      Mixed:
      <span :for={{value, files} <- @info.variants} class="mr-2">
        {Tagging.shown(@field, value) || "(none)"}
        <span class="text-muted">· {file_types(files)}</span>
      </span>
      <button
        :if={!@forced}
        type="button"
        phx-click="resolve"
        phx-target={@target}
        phx-value-field={@resolve}
        class="link"
      >
        Use this value for all files
      </button>
      <span :if={@forced} class="text-success">Will be written to all files</span>
    </div>
    """
  end

  defp file_types(files) do
    files
    |> Enum.frequencies_by(&Format.file_type(FileType.of(&1)))
    |> Enum.map_join(", ", fn {label, n} -> "#{n} #{label}" end)
  end
end
