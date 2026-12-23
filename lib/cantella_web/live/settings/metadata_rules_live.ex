defmodule CantellaWeb.Settings.MetadataRulesLive do
  @moduledoc """
  Settings → Metadata rules (#169): how metadata is established across the
  library. How titles are written (Capitalisation) and the standing
  Policies that propose Tag Changes. Nothing in a file changes by itself;
  a difference is a Suggested value or a Tag Change to approve.
  """
  use CantellaWeb, :live_view

  alias Cantella.{Casing, Library, Naming, Policies, TitleCase}
  alias Cantella.Catalogue.SortName
  alias Cantella.Naming.Pattern

  on_mount {CantellaWeb.UserAuth, {:require, :manage_settings}}

  @sample "cowboys from hell (feat. the band) live at the fillmore"

  @impl true
  def mount(_params, _session, socket) do
    scope = socket.assigns.current_scope
    {:ok, roots} = Library.list_storage_roots(scope)

    {:ok,
     socket
     |> assign(:page_title, "Metadata rules")
     |> assign(:sample, @sample)
     |> assign(:roots, roots)
     |> assign(:library, Naming.library_pattern())
     |> assign(:samples, Naming.samples(scope))
     |> assign(:drafts, Map.new(roots, &{&1.id, &1.naming_pattern || ""}))
     |> assign(
       :root_samples,
       Map.new(roots, &{&1.id, Naming.samples(scope, storage_root_id: &1.id)})
     )
     |> load()}
  end

  defp load(socket) do
    assign(socket,
      style: Casing.style(),
      the_first: SortName.the_first?(),
      main_source: Cantella.Suggestions.MainSource.get(),
      date_style: Cantella.Suggestions.DateStyle.get(),
      exceptions: Enum.join(Casing.exceptions(), "\n"),
      policies: Policies.list()
    )
  end

  @impl true
  def handle_event("style", %{"style" => style}, socket) when style in ["title", "as_is"] do
    :ok = Casing.set_style(socket.assigns.current_scope, String.to_existing_atom(style))
    {:noreply, socket |> put_flash(:info, "Saved.") |> load()}
  end

  def handle_event("date-style", %{"style" => style}, socket)
      when style in ~w(fullest source year) do
    :ok = Cantella.Suggestions.DateStyle.set(socket.assigns.current_scope, style)
    {:noreply, socket |> put_flash(:info, "Saved.") |> load()}
  end

  def handle_event("main-source", %{"main" => main}, socket)
      when main in ~w(musicbrainz discogs) do
    :ok = Cantella.Suggestions.MainSource.set(socket.assigns.current_scope, main)
    {:noreply, socket |> put_flash(:info, "Saved.") |> load()}
  end

  def handle_event("the-first", %{"the" => the}, socket) do
    :ok = SortName.set_the_first(socket.assigns.current_scope, the == "first")
    {:noreply, socket |> put_flash(:info, "Saved.") |> load()}
  end

  def handle_event("exceptions", %{"exceptions" => text}, socket) do
    :ok = Casing.set_exceptions(socket.assigns.current_scope, text)
    {:noreply, socket |> put_flash(:info, "Saved.") |> load()}
  end

  def handle_event("sample", %{"sample" => text}, socket),
    do: {:noreply, assign(socket, :sample, text)}

  def handle_event("enabled", %{"id" => id, "on" => on}, socket) do
    case Policies.set_enabled(socket.assigns.current_scope, id, on == "true") do
      :ok -> {:noreply, socket |> put_flash(:info, "Saved.") |> load()}
      {:error, _} -> {:noreply, put_flash(socket, :error, "Couldn't save that Policy.")}
    end
  end

  def handle_event("run", %{"id" => id}, socket) do
    case Policies.run(socket.assigns.current_scope, id) do
      {:ok, 0} ->
        {:noreply, socket |> put_flash(:info, "Nothing new to propose.") |> load()}

      {:ok, n} ->
        {:noreply,
         socket
         |> put_flash(
           :info,
           ngettext("Proposed 1 Tag Change.", "Proposed %{count} Tag Changes.", n)
         )
         |> load()}

      {:error, :disabled} ->
        {:noreply, put_flash(socket, :error, "Switch the Policy on first.")}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Couldn't run that Policy.")}
    end
  end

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

  defp shown(sample, :title, exceptions),
    do: TitleCase.convert(sample, String.split(exceptions, "\n", trim: true))

  defp shown(sample, :as_is, _exceptions), do: sample

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
      <.header>
        Metadata rules
        <:subtitle>
          How titles and file names are decided across the library.
        </:subtitle>
      </.header>

      <section id="main-source" class="mt-8 space-y-3">
        <h2 class="text-lg font-semibold">Main source</h2>
        <p class="text-sm text-muted">
          When MusicBrainz and Discogs disagree, the Main source's value is the one suggested.
          The other fills in what the Main source leaves empty, and stands in for albums the
          Main source doesn't have.
        </p>
        <form id="main-source-form" phx-change="main-source" class="space-y-2 text-sm">
          <label class="flex items-center gap-2">
            <input
              type="radio"
              name="main"
              value="musicbrainz"
              class="radio radio-sm"
              checked={@main_source == "musicbrainz"}
            /> MusicBrainz
            <span class="text-muted">(recommended: what Picard and media servers read)</span>
          </label>
          <label class="flex items-center gap-2">
            <input
              type="radio"
              name="main"
              value="discogs"
              class="radio radio-sm"
              checked={@main_source == "discogs"}
            /> Discogs
          </label>
        </form>
      </section>

      <section id="date-style" class="mt-8 space-y-3">
        <h2 class="text-lg font-semibold">How precise dates are</h2>
        <p class="text-sm text-muted">
          When a source gives a date with less detail than your files hold, or the other way
          round. A difference is only ever suggested; nothing in a file changes by itself.
        </p>
        <form id="date-style-form" phx-change="date-style" class="space-y-2 text-sm">
          <label class="flex items-center gap-2">
            <input
              type="radio"
              name="style"
              value="fullest"
              class="radio radio-sm"
              checked={@date_style == "fullest"}
            /> Keep the fullest date
            <span class="text-muted">(recommended: 1990-08-28 is never cut back to 1990)</span>
          </label>
          <label class="flex items-center gap-2">
            <input
              type="radio"
              name="style"
              value="source"
              class="radio radio-sm"
              checked={@date_style == "source"}
            /> Follow the Main source
            <span class="text-muted">(its 1990 can replace a fuller 1990-08-28 in your files)</span>
          </label>
          <label class="flex items-center gap-2">
            <input
              type="radio"
              name="style"
              value="year"
              class="radio radio-sm"
              checked={@date_style == "year"}
            /> Year only <span class="text-muted">(1990-08-28 is suggested as 1990)</span>
          </label>
        </form>
      </section>

      <section id="artist-sorting" class="mt-8 space-y-3">
        <h2 class="text-lg font-semibold">Artists starting with “The”</h2>
        <p class="text-sm text-muted">
          Where they go in the Artists and Albums lists, and under which letter.
        </p>
        <form id="artist-sorting-form" phx-change="the-first" class="space-y-2 text-sm">
          <label class="flex items-center gap-2">
            <input
              type="radio"
              name="the"
              value="ignore"
              class="radio radio-sm"
              checked={!@the_first}
            /> Ignore “The” <span class="text-muted">(The Cult is under C)</span>
          </label>
          <label class="flex items-center gap-2">
            <input
              type="radio"
              name="the"
              value="first"
              class="radio radio-sm"
              checked={@the_first}
            /> Keep “The” <span class="text-muted">(The Cult is under T)</span>
          </label>
        </form>
      </section>

      <section id="capitalisation" class="mt-8 space-y-4">
        <h2 class="text-lg font-semibold">Capitalisation</h2>
        <form id="capitalisation-style-form" phx-change="style" class="space-y-2 text-sm">
          <label class="flex items-center gap-2">
            <input
              type="radio"
              name="style"
              value="as_is"
              class="radio radio-sm"
              checked={@style == :as_is}
            /> Titles as the source has them
          </label>
          <label class="flex items-center gap-2">
            <input
              type="radio"
              name="style"
              value="title"
              class="radio radio-sm"
              checked={@style == :title}
            /> Title Case <span class="text-muted">(Cowboys From Hell)</span>
          </label>
        </form>

        <div :if={@style == :title} id="capitalisation-options" class="space-y-4">
          <.form
            for={%{}}
            id="capitalisation-exceptions-form"
            phx-submit="exceptions"
            class="space-y-2"
          >
            <label for="capitalisation-exceptions-text" class="text-sm font-medium">
              Exceptions
              <span class="font-normal text-muted">
                — spellings kept as written, one per line (deadmau5, k.d. lang)
              </span>
            </label>
            <textarea
              name="exceptions"
              id="capitalisation-exceptions-text"
              rows="3"
              spellcheck="false"
              class="textarea w-full font-mono text-sm"
            >{@exceptions}</textarea>
            <button class="btn btn-sm btn-primary">Save</button>
          </.form>

          <form phx-change="sample" class="space-y-1">
            <label for="capitalisation-sample-input" class="text-sm font-medium">Try it</label>
            <input
              type="text"
              name="sample"
              value={@sample}
              id="capitalisation-sample-input"
              phx-debounce="200"
              class="input w-full"
            />
            <p id="capitalisation-sample-result" class="text-sm">
              → <span class="font-medium">{shown(@sample, @style, @exceptions)}</span>
            </p>
          </form>
        </div>
      </section>

      <section id="library-pattern" class="mt-10 space-y-3">
        <h2 class="text-lg font-semibold">
          Naming Pattern
          <a
            href="https://picard-docs.musicbrainz.org/en/extending/scripts.html"
            target="_blank"
            rel="noopener"
            class="link text-sm font-normal"
          >
            Picard syntax
          </a>
        </h2>
        <.form for={%{}} id="library-form" phx-change="change" phx-submit="save" class="space-y-2">
          <textarea
            name="library"
            id="library-pattern-input"
            rows="5"
            spellcheck="false"
            class="textarea w-full font-mono text-sm"
          >{@library}</textarea>
          <div class="flex justify-end gap-2">
            <button type="button" id="use-default" phx-click="default" class="btn btn-sm btn-ghost">
              Picard's default
            </button>
            <button id="save-library" class="btn btn-sm btn-primary">Save</button>
          </div>
        </.form>
        <.preview id="library-preview" pattern={@library} samples={@samples} />
      </section>

      <section :if={@roots != []} id="root-patterns" class="space-y-4">
        <h3 class="font-medium">
          Per Storage Root <span class="font-normal text-muted">— blank uses the library's</span>
        </h3>
        <div
          :for={root <- @roots}
          id={"root-#{root.id}"}
          class="space-y-2 panel"
        >
          <h4 class="font-medium">
            {root.name} <span class="font-mono text-xs text-muted">{root.path}</span>
          </h4>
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
              spellcheck="false"
              placeholder="The library's pattern"
              class="textarea w-full font-mono text-sm"
            >{@drafts[root.id]}</textarea>
            <div class="flex justify-end">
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

      <section id="policies-section" class="mt-10">
        <h2 class="text-lg font-semibold">Policies</h2>
        <ul id="policies" class="row-list mt-3">
          <li :for={policy <- @policies} id={"policy-#{policy.id}"} class="px-4 py-4 space-y-2">
            <div class="flex flex-wrap items-start justify-between gap-3">
              <div class="min-w-0 flex-1 space-y-1">
                <h2 class="font-semibold">{policy.name}</h2>
                <p class="text-sm text-muted">{policy.summary}</p>
                <p class="text-sm">
                  <span :if={policy.waiting > 0}>
                    {ngettext(
                      "1 Release waiting",
                      "%{count} Releases waiting",
                      policy.waiting
                    )}
                  </span>
                  <span :if={policy.waiting == 0} class="text-muted">Nothing waiting</span>
                  <span :if={policy.last_run_at} class="text-muted">
                    · last ran {Calendar.strftime(policy.last_run_at, "%d %b %Y %H:%M")}
                  </span>
                </p>
              </div>
              <div class="flex items-center gap-3 shrink-0">
                <label class="flex items-center gap-2 text-sm">
                  <input
                    type="checkbox"
                    id={"policy-#{policy.id}-toggle"}
                    class="toggle toggle-sm"
                    checked={policy.enabled}
                    phx-click="enabled"
                    phx-value-id={policy.id}
                    phx-value-on={to_string(!policy.enabled)}
                  /> On
                </label>
                <button
                  id={"policy-#{policy.id}-run"}
                  type="button"
                  class="btn btn-sm"
                  phx-click="run"
                  phx-value-id={policy.id}
                  disabled={!policy.enabled}
                >
                  Run now
                </button>
              </div>
            </div>
          </li>
        </ul>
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
