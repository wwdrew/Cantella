defmodule CantellaWeb.OrganisationLive do
  @moduledoc """
  Naming Patterns (ADR-0010): the library's, and any Storage Root's own,
  each previewed on files from the library as it's typed. Admins change
  them; everyone else can see them.
  """
  use CantellaWeb, :live_view

  alias Cantella.{Authorization, Library, Naming}
  alias Cantella.Naming.Pattern

  on_mount {CantellaWeb.UserAuth, {:require, :view_library}}

  @impl true
  def mount(_params, _session, socket) do
    scope = socket.assigns.current_scope
    {:ok, roots} = Library.list_storage_roots(scope)

    {:ok,
     socket
     |> assign(:page_title, "Organisation")
     |> assign(:can_edit, Authorization.can?(scope, :manage_settings))
     |> assign(:roots, roots)
     |> assign(:library, Naming.library_pattern())
     |> assign(:samples, Naming.samples(scope))
     |> assign(:drafts, Map.new(roots, &{&1.id, &1.naming_pattern || ""}))
     |> assign(
       :root_samples,
       Map.new(roots, &{&1.id, Naming.samples(scope, storage_root_id: &1.id)})
     )}
  end

  @impl true
  def handle_event("change", %{"library" => pattern}, socket),
    do: {:noreply, assign(socket, :library, pattern)}

  def handle_event("change", %{"root" => id, "pattern" => pattern}, socket),
    do: {:noreply, update(socket, :drafts, &Map.put(&1, id, pattern))}

  def handle_event("save", %{"library" => pattern}, socket) do
    case Naming.put_library_pattern(socket.assigns.current_scope, pattern) do
      :ok ->
        {:noreply,
         socket
         |> assign(:library, Naming.library_pattern())
         |> put_flash(:info, "Saved the library's Naming Pattern.")}

      {:error, message} when is_binary(message) ->
        {:noreply, put_flash(socket, :error, message)}
    end
  end

  def handle_event("default", _params, socket),
    do: {:noreply, assign(socket, :library, Naming.default_pattern())}

  def handle_event("save", %{"root" => id, "pattern" => pattern}, socket) do
    root = Enum.find(socket.assigns.roots, &(&1.id == id))

    case Naming.put_root_pattern(socket.assigns.current_scope, root, pattern) do
      {:ok, root} ->
        {:noreply,
         socket
         |> update(:roots, &Enum.map(&1, fn r -> if r.id == id, do: root, else: r end))
         |> update(:drafts, &Map.put(&1, id, root.naming_pattern || ""))
         |> put_flash(:info, "Saved #{root.name}'s Naming Pattern.")}

      {:error, %Ecto.Changeset{errors: [{_, {message, _}} | _]}} ->
        {:noreply, put_flash(socket, :error, message)}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
      <.header eyebrow="Manage" icon="hero-folder">
        Organisation
        <:subtitle>
          How files are named when you rename them. Nothing moves until you choose
          "Rename files…" on a Release.
        </:subtitle>
        <:actions>
          <.link navigate={~p"/library/files"} id="organisation-files" class="btn btn-sm btn-ghost">
            <.icon name="hero-document" class="size-4" /> Files
          </.link>
          <.link navigate={~p"/renames"} id="rename-history" class="btn btn-sm btn-ghost">
            <.icon name="hero-clock" class="size-4" /> Rename history
          </.link>
          <.link
            navigate={~p"/recycle-bin"}
            id="organisation-recycle-bin"
            class="btn btn-sm btn-ghost"
          >
            <.icon name="hero-trash" class="size-4" /> Recycle Bin
          </.link>
        </:actions>
      </.header>

      <section id="library-pattern" class="space-y-3">
        <h2 class="font-semibold">Naming Pattern</h2>
        <p class="text-sm text-subtle">
          Written in MusicBrainz Picard's naming syntax, so a script from Picard works here. Use <code>%albumartist%</code>, <code>%album%</code>, <code>%date%</code>, <code>%discnumber%</code>, <code>%tracknumber%</code>,
          <code>%title%</code>
          and
          functions such as <code>$if</code>, <code>$num</code>
          and <code>$left</code>; <code>/</code>
          starts a folder.
          <a
            href="https://picard-docs.musicbrainz.org/en/extending/scripts.html"
            target="_blank"
            rel="noopener"
            class="link"
          >
            Picard's guide
          </a>
        </p>
        <.form for={%{}} id="library-form" phx-change="change" phx-submit="save" class="space-y-2">
          <textarea
            name="library"
            id="library-pattern-input"
            rows="5"
            readonly={!@can_edit}
            spellcheck="false"
            class="textarea w-full font-mono text-sm"
          >{@library}</textarea>
          <div :if={@can_edit} class="flex justify-end gap-2">
            <button type="button" id="use-default" phx-click="default" class="btn btn-sm btn-ghost">
              Picard's default
            </button>
            <button id="save-library" class="btn btn-sm btn-primary">Save</button>
          </div>
        </.form>
        <.preview id="library-preview" pattern={@library} samples={@samples} />
      </section>

      <section :if={@roots != []} id="root-patterns" class="mt-8 space-y-4">
        <div>
          <h2 class="font-semibold">Storage Roots</h2>
          <p class="text-sm text-subtle">
            A Storage Root can name its files its own way, say a flat folder for your phone. Leave
            it blank to use the library's pattern.
          </p>
        </div>
        <div
          :for={root <- @roots}
          id={"root-#{root.id}"}
          class="space-y-2 panel"
        >
          <h3 class="font-medium">
            {root.name} <span class="font-mono text-xs text-muted">{root.path}</span>
          </h3>
          <.form
            for={%{}}
            id={"root-form-#{root.id}"}
            phx-change="change"
            phx-submit="save"
            class="space-y-2"
          >
            <input type="hidden" name="root" value={root.id} />
            <textarea
              name="pattern"
              rows="2"
              readonly={!@can_edit}
              spellcheck="false"
              placeholder="The library's pattern"
              class="textarea w-full font-mono text-sm"
            >{@drafts[root.id]}</textarea>
            <div :if={@can_edit} class="flex justify-end">
              <button class="btn btn-sm">Save</button>
            </div>
          </.form>
          <.preview
            id={"root-preview-#{root.id}"}
            pattern={if @drafts[root.id] in ["", nil], do: @library, else: @drafts[root.id]}
            samples={@root_samples[root.id]}
          />
        </div>
      </section>
    </Layouts.app>
    """
  end

  attr :id, :string, required: true
  attr :pattern, :string, required: true
  attr :samples, :list, required: true

  # What the pattern names a few of the library's files.
  defp preview(assigns) do
    assigns = assign(assigns, :error, parse_error(assigns.pattern))

    ~H"""
    <div id={@id} class="text-sm">
      <p :if={@error} class="text-error">
        <.icon name="hero-exclamation-circle" class="size-4" /> {@error}
      </p>
      <p :if={!@error and @samples == []} class="text-muted">
        Add some music to see examples.
      </p>
      <ul :if={!@error and @samples != []} class="space-y-1">
        <li :for={{sample, result} <- Naming.preview(@pattern, @samples)} class="font-mono text-xs">
          <span class="text-faint">{sample.file.relative_path}</span>
          <br />→ <span :if={match?({:ok, _}, result)}>{elem(result, 1)}</span>
          <span :if={match?({:error, _}, result)} class="text-error">{elem(result, 1)}</span>
        </li>
      </ul>
    </div>
    """
  end

  defp parse_error(pattern) do
    case Pattern.parse(pattern) do
      {:ok, _} -> nil
      {:error, message} -> message
    end
  end
end
