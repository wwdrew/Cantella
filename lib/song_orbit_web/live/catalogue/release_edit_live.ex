defmodule SongOrbitWeb.Catalogue.ReleaseEditLive do
  @moduledoc """
  Editing a Release's tags (ADR-0009): the form, then a preview of what
  each file will get, then approval, which queues writing.
  """
  use SongOrbitWeb, :live_view

  alias SongOrbit.Tagging
  alias SongOrbit.Library.FileType
  alias SongOrbitWeb.Format

  on_mount {SongOrbitWeb.UserAuth, {:require, :edit_library}}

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
         |> assign(:plan, nil)}

      {:error, _} ->
        {:ok,
         socket
         |> put_flash(:error, "That Release isn't in the catalogue.")
         |> push_navigate(to: ~p"/releases")}
    end
  end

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
    {:noreply, socket |> assign(:params, params) |> assign(:plan, plan)}
  end

  def handle_event("back", _params, socket), do: {:noreply, assign(socket, :plan, nil)}

  def handle_event("write", _params, socket) do
    %{current_scope: scope, editor: editor, plan: plan} = socket.assigns
    {:ok, _change} = Tagging.create_change(scope, editor.release, plan)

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
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket}>
      <.link
        navigate={~p"/releases/#{@editor.release.id}"}
        class="text-sm text-base-content/70 hover:underline"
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
                </tr>
              </thead>
              <tbody>
                <tr
                  :for={%{track: track, values: values} <- @editor.tracks}
                  id={"edit-track-#{track.id}"}
                >
                  <td :for={field <- [:disc, :track, :title, :artist]} class="align-top">
                    <input
                      type="text"
                      name={"tracks[#{track.id}][#{field}]"}
                      value={@params["tracks"][track.id][to_string(field)]}
                      aria-label={"#{Tagging.label(field)} for #{track.title}"}
                      class={["input input-sm w-full", field in [:disc, :track] && "tabular-nums"]}
                    />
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
          class="rounded-box border border-base-300 p-4"
        >
          <summary class="cursor-pointer font-semibold">
            Other tags
            <span class="font-normal text-base-content/60">· kept exactly as they are</span>
          </summary>
          <dl class="mt-3 grid gap-x-6 gap-y-1 text-sm sm:grid-cols-[12rem_1fr]">
            <%= for tag <- @editor.other_tags do %>
              <dt class="truncate font-mono text-xs text-base-content/70">{tag.key}</dt>
              <dd class="min-w-0">
                <p :for={value <- tag.values} class="truncate" title={value.value}>
                  {value.value}
                  <span :if={length(tag.values) > 1} class="text-xs text-base-content/50">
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

      <.preview :if={@plan} plan={@plan} />
    </Layouts.app>
    """
  end

  attr :field, :atom, required: true
  attr :name, :string, required: true
  attr :value, :string, required: true
  attr :info, :map, required: true
  attr :forced, :boolean, required: true
  attr :resolve, :string, required: true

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
          class="checkbox checkbox-sm"
        />
        <span>Compilation (tracks by different artists)</span>
      </label>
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
        class="input w-full"
      />
      <.mixed info={@info} field={@field} resolve={@resolve} forced={@forced} />
    </div>
    """
  end

  defp placeholder(:genre), do: "Jazz Metal, Avant-garde"
  defp placeholder(field) when field in [:date, :original_date], do: "2010 or 2010-01-25"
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
        <span class="text-base-content/60">· {file_types(files)}</span>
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

  attr :plan, :map, required: true

  defp preview(assigns) do
    ~H"""
    <section id="tag-preview" class="space-y-4">
      <div :if={@plan.files == [] and @plan.unwritable == []} class="alert text-sm">
        Nothing to change: every file already has these values.
      </div>

      <ul :if={@plan.notices != []} id="preview-notices" class="space-y-1 text-sm">
        <li :for={notice <- @plan.notices} class="flex items-center gap-2 text-info">
          <.icon name="hero-information-circle" class="size-4" /> {notice}
        </li>
      </ul>

      <div :if={@plan.files != []}>
        <h2 class="mb-2 font-semibold">
          {ngettext("1 file will change", "%{count} files will change", length(@plan.files))}
          <span :if={@plan.unchanged > 0} class="font-normal text-base-content/60">
            · {ngettext("1 already up to date", "%{count} already up to date", @plan.unchanged)}
          </span>
        </h2>
        <ul class="divide-y divide-base-300 rounded-box border border-base-300">
          <li :for={entry <- @plan.files} class="px-4 py-2 text-sm" data-file={entry.file.id}>
            <p class="font-mono text-xs text-base-content/70">
              {entry.file.relative_path}
              <span class="badge badge-ghost badge-xs ml-1">
                {Format.file_type(FileType.of(entry.file))}
              </span>
            </p>
            <.diffs fields={entry.fields} />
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
        <button id="back-to-editor" phx-click="back" class="btn btn-ghost">Back</button>
        <button
          :if={@plan.files != [] or @plan.unwritable != []}
          id="write-tags"
          phx-click="write"
          class="btn btn-primary"
        >
          {if @plan.files != [], do: "Write tags", else: "Keep the edit"}
        </button>
      </div>
    </section>
    """
  end

  attr :fields, :map, required: true

  defp diffs(assigns) do
    ~H"""
    <dl class="mt-1 grid grid-cols-[9rem_1fr] gap-x-3 gap-y-0.5">
      <%= for {field, {old, new}} <- Enum.sort_by(@fields, &field_order(elem(&1, 0))) do %>
        <dt class="capitalize text-base-content/60">{Tagging.label(field)}</dt>
        <dd>
          <span class="text-base-content/50 line-through">
            {Tagging.shown(field, old) || "(none)"}
          </span>
          → <span class="font-medium">{Tagging.shown(field, new) || "(removed)"}</span>
        </dd>
      <% end %>
    </dl>
    """
  end

  defp field_order(field),
    do: Enum.find_index(Tagging.release_fields() ++ Tagging.track_fields(), &(&1 == field))
end
