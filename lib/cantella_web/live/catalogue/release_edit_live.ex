defmodule CantellaWeb.Catalogue.ReleaseEditLive do
  @moduledoc """
  Editing a Release's tags (ADR-0009): the form, then a preview of what
  each file will get, then approval, which queues writing. Opened with
  `?use=label,country:musicbrainz`, it goes straight to the preview of
  accepting those Suggested values (a source picks a conflict's value).
  """
  use CantellaWeb, :live_view

  alias Cantella.Tagging
  alias Cantella.Tagging.Locks
  alias Cantella.Library.FileType
  alias CantellaWeb.Format
  import CantellaWeb.TaggingComponents, only: [tag_preview: 1]

  on_mount {CantellaWeb.UserAuth, {:require, :edit_library}}

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    case Tagging.editor(socket.assigns.current_scope, id) do
      {:ok, editor} ->
        {:ok,
         socket
         |> assign(:page_title, "Edit #{editor.release.title}")
         |> assign(:editor, editor)
         |> assign(:params, initial_params(editor))
         |> assign(:forced, MapSet.new())
         |> assign(:locks, Locks.for_release(editor.release.id))
         |> assign(:plan, nil)}

      {:error, _} ->
        {:ok,
         socket
         |> put_flash(:error, "That Release isn't in the catalogue.")
         |> push_navigate(to: ~p"/releases")}
    end
  end

  @impl true
  def handle_params(%{"use" => use}, _uri, socket) do
    %{current_scope: scope, editor: editor} = socket.assigns

    wanted = Cantella.Suggestions.parse_wanted(use)
    edits = Cantella.Suggestions.edits(editor.release, wanted)
    tracks = Cantella.Suggestions.track_edits(editor.release, wanted)

    if edits == %{} and tracks == %{} do
      {:noreply, put_flash(socket, :error, "Those suggestions no longer apply.")}
    else
      {:ok, plan} = Tagging.plan(scope, editor.release, %{release: edits, tracks: tracks})
      accepted = Cantella.Suggestions.accepted(editor.release, wanted)
      {:noreply, assign(socket, plan: plan, accepted: accepted)}
    end
  end

  # A locked field another tool changed (#150): preview writing its
  # locked value back, past the lock.
  def handle_params(%{"put_back" => lock_id}, _uri, socket) do
    %{current_scope: scope, editor: editor} = socket.assigns

    case Locks.get(lock_id) do
      %{release_id: release_id} = lock when release_id == editor.release.id ->
        field = String.to_existing_atom(lock.field)
        value = put_back_value(field, lock.value)

        edits =
          if lock.track_id,
            do: %{release: %{}, tracks: %{lock.track_id => %{field => value}}},
            else: %{release: %{field => value}, tracks: %{}}

        {:ok, plan} = Tagging.plan(scope, editor.release, edits, ignore_locks: true)
        {:noreply, assign(socket, plan: plan, accepted: %{})}

      _ ->
        {:noreply, put_flash(socket, :error, "That lock is gone.")}
    end
  end

  def handle_params(_params, _uri, socket), do: {:noreply, socket}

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
    %{current_scope: scope, editor: editor} = socket.assigns
    params = %{"release" => release, "tracks" => tracks}
    edits = edits(editor, params, socket.assigns.forced)
    {:ok, plan} = Tagging.plan(scope, editor.release, edits)
    # Edited by hand: no longer just the suggestions accepted.
    {:noreply, socket |> assign(:params, params) |> assign(plan: plan, accepted: %{})}
  end

  def handle_event("back", _params, socket), do: {:noreply, assign(socket, :plan, nil)}

  def handle_event("unlock", %{"field" => name} = params, socket) do
    %{current_scope: scope, editor: editor} = socket.assigns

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
    %{current_scope: scope, editor: editor, plan: plan} = socket.assigns
    accepted = socket.assigns[:accepted] || %{}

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

    {:noreply,
     socket
     |> put_flash(:info, message)
     |> push_navigate(to: ~p"/releases/#{editor.release.id}")}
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
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
      <div id="release-edit-scroll" phx-hook=".ScrollHash" phx-update="ignore"></div>
      <script :type={Phoenix.LiveView.ColocatedHook} name=".ScrollHash">
        export default {
          mounted() {
            const id = window.location.hash?.slice(1)
            if (id) {
              requestAnimationFrame(() =>
                document.getElementById(id)?.scrollIntoView({ behavior: "smooth", block: "center" })
              )
            }
          }
        }
      </script>
      <.link
        navigate={~p"/releases/#{@editor.release.id}"}
        class="text-sm text-subtle hover:underline"
      >
        ← {@editor.release.title}
      </.link>
      <.header>
        Edit tags
        <:subtitle>
          Changes are written to every file of this Release, including its Copies, after you've
          checked a preview.
        </:subtitle>
      </.header>

      <.form
        :if={!@plan}
        for={%{}}
        id="release-editor"
        phx-change="change"
        phx-submit="preview"
        class="space-y-6"
      >
        <section class="grid gap-x-4 sm:grid-cols-2">
          <.field_input
            :for={field <- Tagging.release_fields()}
            field={field}
            name={"release[#{field}]"}
            value={@params["release"][to_string(field)]}
            info={@editor.values[field]}
            forced={MapSet.member?(@forced, to_string(field))}
            resolve={to_string(field)}
            locked={Map.has_key?(@locks.release, field)}
          />
        </section>

        <section>
          <h2 class="mb-2 font-semibold">Tracks</h2>
          <div class="overflow-x-auto rounded-box border border-base-300">
            <table id="track-editor" class="table table-sm">
              <thead>
                <tr>
                  <th class="w-16">Disc</th>
                  <th class="w-16">Track</th>
                  <th>Title</th>
                  <th>Artist</th>
                  <th>Artist sort</th>
                  <th>Composer</th>
                  <th class="w-36">ISRC</th>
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
          <.link navigate={~p"/releases/#{@editor.release.id}"} class="btn btn-ghost">Cancel</.link>
          <button id="preview-changes" class="btn btn-primary">Preview changes</button>
        </div>
      </.form>

      <.tag_preview :if={@plan} plan={@plan} />
    </Layouts.app>
    """
  end

  attr :field, :atom, required: true
  attr :name, :string, required: true
  attr :value, :string, required: true
  attr :info, :map, required: true
  attr :forced, :boolean, required: true
  attr :resolve, :string, required: true
  attr :locked, :boolean, default: false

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
        <span>Compilation (tracks by different artists)</span>
      </label>
      <.unlock :if={@locked} field={@field} />
      <.mixed info={@info} field={@field} resolve={@resolve} forced={@forced} />
    </div>
    """
  end

  defp field_input(assigns) do
    ~H"""
    <div class="fieldset mb-2">
      <label for={"release-#{@field}"} class="label mb-1 capitalize">{Tagging.label(@field)}</label>
      <input
        type="text"
        id={"release-#{@field}"}
        name={@name}
        value={@value}
        placeholder={placeholder(@field)}
        readonly={@locked}
        class={["input w-full", @locked && "input-disabled"]}
      />
      <.unlock :if={@locked} field={@field} />
      <.mixed info={@info} field={@field} resolve={@resolve} forced={@forced} />
    </div>
    """
  end

  attr :field, :atom, required: true

  defp unlock(assigns) do
    ~H"""
    <button
      id={"unlock-#{@field}"}
      type="button"
      phx-click="unlock"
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
