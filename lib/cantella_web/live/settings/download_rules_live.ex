defmodule CantellaWeb.Settings.DownloadRulesLive do
  @moduledoc """
  Settings → Download Rules (#121, decision 6): Quality, Release and
  Metadata Profiles, as Lidarr's, and which of each the library uses.
  An Artist can use others, on their page.
  """
  use CantellaWeb, :live_view

  alias Cantella.Acquisition.Rules
  alias Cantella.Discogs.Item

  on_mount {CantellaWeb.UserAuth, {:require, :manage_settings}}

  @kinds [:quality, :release, :metadata]

  @impl true
  def mount(_params, _session, socket) do
    {:ok, socket |> assign(page_title: "Download Rules", editing: nil, form: nil) |> load()}
  end

  defp load(socket) do
    assign(socket,
      profiles: Map.new(@kinds, &{&1, Rules.list(&1)}),
      library: Map.new(@kinds, &{&1, Rules.library(&1)}),
      preferred_source: Rules.preferred_source()
    )
  end

  @impl true
  def handle_event("new", %{"kind" => kind}, socket),
    do: {:noreply, edit(socket, kind(kind), Rules.new(kind(kind)))}

  def handle_event("edit", %{"kind" => kind, "id" => id}, socket) do
    case Rules.get(kind(kind), id) do
      nil -> {:noreply, gone(socket)}
      profile -> {:noreply, edit(socket, kind(kind), profile)}
    end
  end

  def handle_event("cancel", _params, socket),
    do: {:noreply, assign(socket, editing: nil, form: nil)}

  def handle_event("save", %{"profile" => params}, socket) do
    {kind, profile} = socket.assigns.editing

    case Rules.save(socket.assigns.current_scope, profile, attrs(kind, params)) do
      {:ok, _} ->
        {:noreply,
         socket |> put_flash(:info, "Saved.") |> assign(editing: nil, form: nil) |> load()}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, :form, to_form(changeset, as: :profile))}
    end
  end

  def handle_event("delete", %{"kind" => kind, "id" => id}, socket) do
    with %{} = profile <- Rules.get(kind(kind), id),
         :ok <- Rules.delete(socket.assigns.current_scope, profile) do
      {:noreply, socket |> put_flash(:info, "Deleted.") |> load()}
    else
      nil -> {:noreply, gone(socket)}
      {:error, message} when is_binary(message) -> {:noreply, put_flash(socket, :error, message)}
      {:error, _} -> {:noreply, put_flash(socket, :error, "That couldn't be done.")}
    end
  end

  def handle_event("preferred-source", %{"source" => source}, socket) do
    :ok = Rules.set_preferred_source(socket.assigns.current_scope, source)
    {:noreply, socket |> put_flash(:info, "Saved.") |> load()}
  end

  def handle_event("library", %{"kind" => kind, "id" => id}, socket) do
    :ok = Rules.set_library(socket.assigns.current_scope, kind(kind), id)
    {:noreply, socket |> put_flash(:info, "Saved.") |> load()}
  end

  # Deleted in another tab, or by another Admin, since the page loaded.
  defp gone(socket),
    do: socket |> put_flash(:error, "That profile is already gone.") |> load()

  defp kind(kind) when kind in ~w(quality release metadata), do: String.to_existing_atom(kind)

  defp edit(socket, kind, profile),
    do:
      assign(socket, editing: {kind, profile}, form: to_form(Rules.change(profile), as: :profile))

  # The form's text into each profile's fields.
  defp attrs(:quality, params),
    do: %{
      "name" => params["name"],
      "qualities" => Map.get(params, "qualities", []),
      "cutoff" => params["cutoff"]
    }

  defp attrs(:release, params) do
    %{
      "name" => params["name"],
      "required" => terms(params["required"]),
      "ignored" => terms(params["ignored"]),
      "preferred" =>
        for line <- String.split(params["preferred"] || "", "\n"),
            [term | score] = String.split(line, "="),
            String.trim(term) != "" do
          score = score |> List.first("0") |> String.trim() |> Integer.parse()

          %{
            "term" => String.trim(term),
            "score" => if(score == :error, do: 0, else: elem(score, 0))
          }
        end
    }
  end

  defp attrs(:metadata, params),
    do: %{"name" => params["name"], "kinds" => Map.get(params, "kinds", [])}

  defp terms(text),
    do: (text || "") |> String.split(",") |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket} nav={assigns[:nav]}>
      <.header>
        Download Rules
        <:subtitle>
          What a search result must be to be grabbed, and which is best, as Lidarr's profiles. The
          library uses one of each; an Artist can use others, on their page.
        </:subtitle>
      </.header>

      <form
        id="preferred-source-form"
        phx-change="preferred-source"
        class="mt-6 flex flex-wrap items-center gap-2 panel text-sm"
      >
        <label for="preferred-source" class="font-semibold">Preferred source</label>
        <select id="preferred-source" name="source" class="select select-sm w-auto">
          {Phoenix.HTML.Form.options_for_select(
            [{"Soulseek", "soulseek"}, {"Torrents", "torrent"}, {"Usenet", "usenet"}],
            @preferred_source
          )}
        </select>
        <span class="text-muted">
          Between results otherwise equal: after quality and preferred words, before seeders or a
          Soulseek user's free slot and queue.
        </span>
      </form>

      <section
        :for={{kind, title, blurb} <- sections()}
        id={"profiles-#{kind}"}
        class="mt-6 space-y-2 panel"
      >
        <div class="flex items-center gap-2">
          <h2 class="font-semibold">{title}</h2>
          <button id={"new-#{kind}"} phx-click="new" phx-value-kind={kind} class="btn btn-xs ml-auto">
            <.icon name="hero-plus" class="size-3" /> New
          </button>
        </div>
        <p class="text-sm text-muted">{blurb}</p>
        <ul class="divide-y divide-base-300">
          <li
            :for={profile <- @profiles[kind]}
            id={"profile-#{profile.id}"}
            class="flex flex-wrap items-center gap-2 py-2 text-sm"
          >
            <span class="font-medium">{profile.name}</span>
            <span class="text-subtle">{describe(kind, profile)}</span>
            <span
              :if={@library[kind] && @library[kind].id == profile.id}
              class="badge badge-sm badge-primary"
            >
              The library's
            </span>
            <div class="ml-auto flex gap-1">
              <button
                :if={!(@library[kind] && @library[kind].id == profile.id)}
                phx-click="library"
                phx-value-kind={kind}
                phx-value-id={profile.id}
                class="btn btn-xs btn-ghost"
              >
                Use for the library
              </button>
              <button
                phx-click="edit"
                phx-value-kind={kind}
                phx-value-id={profile.id}
                class="btn btn-xs btn-ghost"
              >
                Edit
              </button>
              <button
                phx-click="delete"
                phx-value-kind={kind}
                phx-value-id={profile.id}
                data-confirm={"Delete #{profile.name}? Artists using it go back to the library's."}
                class="btn btn-xs btn-ghost text-error"
              >
                Delete
              </button>
            </div>
          </li>
        </ul>
        <.profile_form :if={match?({^kind, _}, @editing)} kind={kind} form={@form} />
      </section>
    </Layouts.app>
    """
  end

  defp sections do
    [
      {:quality, "Quality Profiles",
       "Which qualities may be grabbed, best first, and the cutoff: once an album is held at it, Cantella stops looking for better."},
      {:release, "Release Profiles",
       "Words a result must have (any one), mustn't have, or is preferred for. Preferred words add their score."},
      {:metadata, "Metadata Profiles",
       "Which kinds of Discography entry count when an Artist's albums are Wanted for them."}
    ]
  end

  defp describe(:quality, p),
    do:
      "#{Enum.map_join(p.qualities, ", ", &Rules.quality_name/1)} · cutoff #{Rules.quality_name(p.cutoff)}"

  defp describe(:release, p) do
    [
      p.required != [] && "must have #{Enum.join(p.required, ", ")}",
      p.ignored != [] && "never #{Enum.join(p.ignored, ", ")}",
      p.preferred != [] &&
        "prefers #{Enum.map_join(p.preferred, ", ", &"#{&1["term"]} (#{&1["score"]})")}"
    ]
    |> Enum.filter(& &1)
    |> Enum.join(" · ")
  end

  defp describe(:metadata, p), do: Enum.join(p.kinds, ", ")

  attr :kind, :atom, required: true
  attr :form, :any, required: true

  defp profile_form(assigns) do
    ~H"""
    <.form
      for={@form}
      id={"profile-form-#{@kind}"}
      phx-submit="save"
      class="space-y-2 rounded-box bg-base-200 p-4 text-sm"
    >
      <.input field={@form[:name]} label="Name" class="input input-sm w-72" />
      <%= case @kind do %>
        <% :quality -> %>
          <fieldset>
            <legend class="mb-1">Qualities, best first</legend>
            <label :for={q <- Rules.qualities()} class="mr-4 inline-flex items-center gap-1">
              <input
                type="checkbox"
                name="profile[qualities][]"
                value={q}
                checked={q in (@form[:qualities].value || [])}
                class="checkbox checkbox-xs"
              />
              {Rules.quality_name(q)}
            </label>
          </fieldset>
          <.input
            field={@form[:cutoff]}
            type="select"
            label="Cutoff"
            options={Enum.map(Rules.qualities(), &{Rules.quality_name(&1), &1})}
            class="select select-sm w-auto"
          />
          <p
            :for={{_, {msg, _}} <- Enum.filter(@form.errors, &(elem(&1, 0) == :qualities))}
            class="text-error"
          >
            Qualities: {msg}
          </p>
        <% :release -> %>
          <.input
            field={@form[:required]}
            value={Enum.join(@form[:required].value || [], ", ")}
            label="Must have one of (commas between)"
          />
          <.input
            field={@form[:ignored]}
            value={Enum.join(@form[:ignored].value || [], ", ")}
            label="Must not have (commas between)"
          />
          <.input
            field={@form[:preferred]}
            type="textarea"
            value={
              Enum.map_join(@form[:preferred].value || [], "\n", &"#{&1["term"]} = #{&1["score"]}")
            }
            label="Preferred, one per line: word = score"
          />
        <% :metadata -> %>
          <fieldset>
            <legend class="mb-1">Kinds that count</legend>
            <label :for={k <- Item.kinds()} class="mr-4 inline-flex items-center gap-1">
              <input
                type="checkbox"
                name="profile[kinds][]"
                value={k}
                checked={to_string(k) in (@form[:kinds].value || [])}
                class="checkbox checkbox-xs"
              />
              {k |> to_string() |> String.capitalize()}
            </label>
          </fieldset>
          <p
            :for={{_, {msg, _}} <- Enum.filter(@form.errors, &(elem(&1, 0) == :kinds))}
            class="text-error"
          >
            Kinds: {msg}
          </p>
      <% end %>
      <div class="flex gap-2">
        <button class="btn btn-sm btn-primary">Save</button>
        <button type="button" phx-click="cancel" class="btn btn-sm btn-ghost">Cancel</button>
      </div>
    </.form>
    """
  end
end
