defmodule SongOrbitWeb.Catalogue.ArtworkFixLive do
  @moduledoc """
  Previewing Artwork Changes before anything is written (#64): one
  Release's fix, with its pictures to pick from when they disagree, or
  several one-answer fixes approved together.
  """
  use SongOrbitWeb, :live_view

  import SongOrbitWeb.TaggingComponents

  alias SongOrbit.Artwork.Fix

  on_mount {SongOrbitWeb.UserAuth, {:require, :edit_library}}

  @impl true
  def handle_params(%{"id" => id, "extras" => _}, _uri, socket) do
    case Fix.plan_extras(socket.assigns.current_scope, id) do
      {:ok, plan} ->
        {:noreply, assign(socket, page_title: "Add images", plan: plan, plans: nil)}

      {:error, _} ->
        {:noreply, push_navigate(socket, to: ~p"/releases/artwork")}
    end
  end

  def handle_params(%{"id" => id} = params, _uri, socket) do
    case Fix.plan(socket.assigns.current_scope, id, params["pick"]) do
      {:ok, plan} ->
        {:noreply, assign(socket, page_title: "Fix the cover", plan: plan, plans: nil)}

      {:error, :no_artwork} ->
        {:noreply,
         socket
         |> put_flash(:error, "There's no art to fix this from yet.")
         |> push_navigate(to: ~p"/releases/artwork")}

      {:error, _} ->
        {:noreply, push_navigate(socket, to: ~p"/releases/artwork")}
    end
  end

  def handle_params(params, _uri, socket) do
    plans =
      for id <- String.split(params["ids"] || "", ",", trim: true),
          {:ok, %{needs_pick: false} = plan} <- [Fix.plan(socket.assigns.current_scope, id)],
          plan.files != [] or plan.folder != [] or plan.unwritable != [],
          do: plan

    {:noreply, assign(socket, page_title: "Fix covers", plan: nil, plans: plans)}
  end

  @impl true
  def handle_event("back", _params, socket),
    do: {:noreply, push_navigate(socket, to: ~p"/releases/artwork")}

  def handle_event("write", _params, %{assigns: %{plan: %{extras: _} = plan}} = socket) do
    case Fix.apply_extras(socket.assigns.current_scope, plan.release.id) do
      {:ok, _change} ->
        {:noreply,
         socket
         |> put_flash(:info, "Adding the images. You can undo it from Tag history.")
         |> push_navigate(to: ~p"/releases/#{plan.release.id}")}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "That couldn't be done.")}
    end
  end

  def handle_event("write", _params, %{assigns: %{plan: %{} = plan}} = socket) do
    case Fix.apply(socket.assigns.current_scope, plan.release.id, plan.pick) do
      {:ok, _change} ->
        {:noreply,
         socket
         |> put_flash(:info, "Writing the cover. You can undo it from Tag history.")
         |> push_navigate(to: ~p"/releases/#{plan.release.id}")}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "That couldn't be done. Look at the preview again.")}
    end
  end

  def handle_event("write-all", _params, socket) do
    written =
      Enum.count(socket.assigns.plans, fn plan ->
        match?({:ok, _}, Fix.apply(socket.assigns.current_scope, plan.release.id))
      end)

    {:noreply,
     socket
     |> put_flash(:info, ngettext("Fixing 1 cover.", "Fixing %{count} covers.", written))
     |> push_navigate(to: ~p"/releases/artwork")}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket}>
      <.link navigate={~p"/releases/artwork"} class="text-sm text-base-content/70 hover:underline">
        ← Artwork
      </.link>

      <%= if @plan && Map.has_key?(@plan, :extras) do %>
        <.header>
          Add images · {@plan.release.title}
          <:subtitle>
            Your edition's other images from the Cover Art Archive, written to its folder and never embedded.
            Each is downloaded when it's written.
          </:subtitle>
        </.header>
        <.tag_preview plan={@plan} />
      <% end %>

      <%= if @plan && !Map.has_key?(@plan, :extras) do %>
        <.header>
          Fix the cover · {@plan.release.title}
          <:subtitle>
            Nothing is written until you approve it, and an Artwork Change can be undone.
          </:subtitle>
        </.header>

        <section :if={length(@plan.choices) > 1} id="artwork-choices" class="space-y-2">
          <p class="text-sm">
            {if @plan.needs_pick,
              do: "These show different pictures. Which is the cover?",
              else: "The cover:"}
          </p>
          <div class="flex flex-wrap gap-4">
            <.link
              :for={choice <- @plan.choices}
              id={"choice-#{choice.sha256}"}
              patch={~p"/releases/#{@plan.release.id}/artwork?pick=#{choice.sha256}"}
              class={[
                "w-32 space-y-1 rounded-box border-2 p-1 text-xs",
                if(@plan.pick == choice.sha256, do: "border-primary", else: "border-transparent")
              ]}
            >
              <img
                src={~p"/artwork/#{choice.sha256}"}
                alt={Enum.join(choice.where, ", ")}
                class="aspect-square w-full rounded bg-base-300 object-contain"
              />
              <span class="block">{choice.width}×{choice.height}</span>
              <span class="block text-base-content/60">{Enum.join(choice.where, ", ")}</span>
            </.link>
          </div>
        </section>

        <.tag_preview :if={!@plan.needs_pick} plan={@plan} />
      <% end %>

      <%= if !@plan do %>
        <.header>
          Fix covers
          <:subtitle>
            Each Release gets its own Artwork Change, which can be undone. Nothing is written until you approve.
          </:subtitle>
        </.header>

        <p :if={@plans == []} id="artwork-fix-empty" class="text-sm text-base-content/60">
          Nothing to fix here.
        </p>

        <ul id="artwork-fixes" class="divide-y divide-base-300 rounded-box border border-base-300">
          <li :for={plan <- @plans} id={"fix-#{plan.release.id}"} class="space-y-1 px-4 py-3 text-sm">
            <.link
              navigate={~p"/releases/#{plan.release.id}/artwork"}
              class="font-medium hover:underline"
            >
              {plan.release.title}
            </.link>
            <p class="text-base-content/70">
              {ngettext("1 file", "%{count} files", length(plan.files))} · {ngettext(
                "1 folder image",
                "%{count} folder images",
                length(plan.folder)
              )}
              <span :if={plan.unwritable != []} class="text-warning">
                · {ngettext(
                  "1 can't be written",
                  "%{count} can't be written",
                  length(plan.unwritable)
                )}
              </span>
            </p>
            <p :for={notice <- plan.notices} class="text-info">{notice}</p>
          </li>
        </ul>

        <div class="flex justify-end gap-2">
          <button phx-click="back" class="btn btn-ghost">Back</button>
          <button :if={@plans != []} id="write-all" phx-click="write-all" class="btn btn-primary">
            Fix {ngettext("1 cover", "%{count} covers", length(@plans))}
          </button>
        </div>
      <% end %>
    </Layouts.app>
    """
  end
end
